defmodule Koba.Workflow.Dispatch do
  @moduledoc """
  Run the steps of a plan with a worker. Koba saves a claim before each effect.
  A claim without a result needs a lookup of its operation before another start.
  Each reply has its own commit, so one fault does not stop the other branches.
  """

  alias Koba.Workflow.{Agent, Projection, Scheduler, Worker}

  @holds 3
  @losses 2
  @lookup_delay 30
  @tries 8

  @doc "Continue until no step can start and no lookup is due."
  def run(id, revision, options) do
    with {:ok, record, snapshot} <- current(id, revision, options) do
      ready = Enum.filter(snapshot["steps"], &(&1["status"] == "ready"))
      {joins, checks} = Enum.split_with(ready, &(&1["kind"] == "join"))
      lost = Enum.filter(snapshot["steps"], &lookup_due?(&1, now(options)))

      result =
        cond do
          joins != [] -> join(record, snapshot, joins)
          checks != [] -> launch(record, snapshot, checks, nil, options)
          lost != [] -> look_up(snapshot, lost, options)
          true -> :done
        end

      case result do
        :done -> {:ok, snapshot}
        :ok -> run(id, revision, options)
        # Another coordinator saved a decision. Read it before the next choice.
        {:error, :conflict} -> run(id, revision, options)
        error -> error
      end
    end
  end

  @doc "Start one step again after a failed attempt."
  def retry(record, snapshot, step, retry, options) do
    with :ok <- owner(snapshot, options), do: launch(record, snapshot, [step], retry, options)
  end

  @doc "Look for one result again, also after the automatic lookups stop."
  def reconcile(id, revision, step_id, options) do
    with {:ok, _record, snapshot} <- current(id, revision, options) do
      case Enum.find(snapshot["steps"], &(&1["id"] == step_id)) do
        nil -> {:error, :unknown_step}
        %{"status" => "unknown"} = step -> look_up(snapshot, [step], options)
        _ -> {:error, :not_unknown}
      end
    end
  end

  defp current(id, revision, options) do
    with {:ok, record} <- Agent.load(id) do
      snapshot = view(record, options)

      with true <- snapshot["revision"] == revision || {:error, :stale_revision},
           :ok <- owner(snapshot, options),
           do: {:ok, record, snapshot}
    end
  end

  defp view(record, options),
    do: record.events |> Projection.replay() |> Projection.snapshot(now(options))

  defp now(options), do: options[:now] || DateTime.utc_now()

  # One worker owns the results of a workflow. A fixed profile has its own checks.
  defp owner(snapshot, options) do
    cond do
      snapshot["profile"] -> {:error, :unknown_profile}
      snapshot["worker"] == inspect(options[:worker]) -> :ok
      snapshot["worker"] -> {:error, :worker_conflict}
      Enum.any?(snapshot["steps"], &(&1["attempt"] > 0)) -> {:error, :worker_conflict}
      true -> :ok
    end
  end

  defp lookup_due?(%{"status" => "unknown", "claim" => claim, "wake_at" => wake}, now),
    do: claim["lookups"] < Projection.lookups() and (is_nil(wake) or Projection.past?(wake, now))

  defp lookup_due?(_, _), do: false

  defp join(record, snapshot, joins),
    do: save(record, Scheduler.batch(snapshot, Enum.take(joins, snapshot["workers"])))

  defp launch(record, snapshot, steps, retry, options) do
    now = now(options)

    jobs =
      for step <- Enum.take(steps, snapshot["workers"]), do: {step, claim(snapshot, step, now)}

    claims = Map.new(jobs, fn {step, claim} -> {step["id"], claim} end)
    event = event("claim", snapshot, claims, options) |> Map.put("retry", retry)

    with :ok <- save(record, event) do
      Worker.each(
        jobs,
        snapshot["timeout_ms"],
        fn {step, claim} -> options[:worker].run(step, claim["operation"]) end,
        &settle(snapshot["id"], &1, reply(&2), options, @tries)
      )
    end
  end

  # A step that waited or left no result keeps its attempt and operation.
  defp claim(snapshot, step, now) do
    attempt = step["attempt"] + 1

    prior =
      step["claim"] ||
        %{
          "key" => step["key"],
          "revision" => snapshot["revision"],
          "attempt" => attempt,
          "operation" => Projection.digest({snapshot["id"], step["key"], attempt}),
          "launch" => 0,
          "holds" => 0,
          "losses" => 0
        }

    deadline = DateTime.add(now, snapshot["timeout_ms"], :millisecond)

    Map.merge(prior, %{
      "state" => "running",
      "launch" => prior["launch"] + 1,
      "lookups" => 0,
      "wake_at" => DateTime.to_iso8601(deadline)
    })
  end

  defp look_up(snapshot, steps, options) do
    jobs = for step <- Enum.take(steps, snapshot["workers"]), do: {step, step["claim"]}

    Worker.each(
      jobs,
      snapshot["timeout_ms"],
      fn {_step, claim} -> options[:worker].lookup(claim["operation"]) end,
      &settle(snapshot["id"], &1, found(&2), options, @tries)
    )
  end

  defp reply(:passed), do: {:result, "passed", "The worker check passed."}
  defp reply({:failed, reason}), do: {:result, "failed", text(reason)}
  defp reply({:hold, %DateTime{} = wake}), do: {:hold, wake}
  defp reply(_), do: :lost

  defp found({:ok, :passed}), do: reply(:passed)
  defp found({:ok, {:failed, _} = failure}), do: reply(failure)
  defp found(:not_found), do: :absent
  defp found(_), do: :unavailable

  defp text(reason) do
    if is_binary(reason) and String.valid?(reason) and byte_size(reason) in 1..512 and
         not String.contains?(reason, <<0>>),
       do: reason,
       else: "The worker check failed."
  end

  # Only the current claim can receive a reply. A late reply changes nothing.
  defp settle(_id, _job, _reply, _options, 0), do: {:error, :busy}

  defp settle(id, {%{"id" => step_id}, claim} = job, reply, options, tries) do
    with {:ok, record} <- Agent.load(id) do
      snapshot = view(record, options)
      step = Enum.find(snapshot["steps"], &(&1["id"] == step_id))

      if step && step["claim"] == claim do
        case save(record, decide(reply, snapshot, step, claim, options)) do
          {:error, :conflict} -> settle(id, job, reply, options, tries - 1)
          result -> result
        end
      else
        :ok
      end
    end
  end

  defp decide({:result, outcome, reason}, snapshot, step, claim, options),
    do: result(snapshot, step, claim, outcome, reason, options)

  defp decide({:hold, _}, snapshot, step, %{"holds" => @holds} = claim, options),
    do: result(snapshot, step, claim, "failed", "The quota hold limit is reached.", options)

  defp decide({:hold, wake}, snapshot, step, claim, options) do
    update = %{
      "state" => "held",
      "holds" => claim["holds"] + 1,
      "wake_at" => DateTime.to_iso8601(wake)
    }

    changed("hold", snapshot, step, claim, update, options)
  end

  defp decide(:lost, snapshot, step, claim, options),
    do: changed("lost", snapshot, step, claim, %{"state" => "lost", "wake_at" => nil}, options)

  defp decide(:absent, snapshot, step, claim, options) do
    losses = claim["losses"] + 1

    if losses >= @losses do
      reason = "The worker stopped twice without a result."
      result(snapshot, step, claim, "failed", reason, options)
    else
      update = %{"state" => "absent", "losses" => losses, "wake_at" => nil}
      changed("lookup", snapshot, step, claim, update, options)
    end
  end

  defp decide(:unavailable, snapshot, step, claim, options) do
    lookups = claim["lookups"] + 1
    wake = now(options) |> DateTime.add(@lookup_delay) |> DateTime.to_iso8601()
    wake = if lookups < Projection.lookups(), do: wake
    update = %{"state" => "lost", "lookups" => lookups, "wake_at" => wake}
    changed("lookup", snapshot, step, claim, update, options)
  end

  defp changed(kind, snapshot, step, claim, update, options),
    do: event(kind, snapshot, %{step["id"] => Map.merge(claim, update)}, options)

  defp event(kind, snapshot, claims, options) do
    %{
      "kind" => kind,
      "revision" => snapshot["revision"],
      "worker" => inspect(options[:worker]),
      "claims" => claims
    }
  end

  defp result(snapshot, step, claim, outcome, reason, options) do
    facts = %{
      "command" => "worker",
      "worker" => inspect(options[:worker]),
      "operation" => claim["operation"]
    }

    snapshot = %{snapshot | "revision" => claim["revision"]}
    step = %{step | "attempt" => claim["attempt"] - 1}
    evidence = Scheduler.evidence(snapshot, step, outcome, reason, facts)

    %{
      "kind" => "batch",
      "revision" => claim["revision"],
      "retry" => nil,
      "steps" => [step["id"]],
      "results" => %{step["id"] => evidence}
    }
  end

  defp save(record, event) do
    with {:ok, _events} <- Agent.save(record, event) do
      if Process.whereis(Koba.PubSub), do: Koba.Work.broadcast()
      :ok
    end
  end
end
