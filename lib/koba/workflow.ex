defmodule Koba.Workflow do
  @moduledoc """
  Plan and run a local workflow. A caller supplies the scope, checks and targets.
  Synthetic plans can compare supplied values and join the results.
  The local profile uses only the approved checks of this checkout.
  """

  alias Koba.ServerMode

  alias Koba.Workflow.{
    Agent,
    Continuation,
    Dispatch,
    Local,
    Observation,
    Plan,
    Projection,
    Scheduler,
    SDLC
  }

  @doc "Read the recorded checks of the current ticket run, without running any program."
  def observed(repository, number), do: Observation.read(repository, to_string(number))

  @doc false
  def record_checks(run, attempt), do: local(fn -> Observation.record(run, attempt) end)

  @doc "Read the saved local SDLC example without running checks or dispatching anything."
  def sdlc, do: status(SDLC.id(41))

  @doc "Read the saved workflow and its history for a ticket."
  def status(id) do
    with {:ok, record} <- Agent.load(id),
         {:ok, snapshot} <- view(record.events) do
      if snapshot["profile"] == "sdlc" do
        SDLC.status(snapshot, record.events)
      else
        {:ok,
         %{
           "workflow" => snapshot,
           "history" => record.events,
           "status" => snapshot["status"],
           "source" => if(snapshot["profile"] == "koba", do: "local", else: "synthetic"),
           "checkout" => nil,
           "destination" => nil,
           "verification" => nil
         }}
      end
    end
  end

  @doc "Run or resume the fixed local SDLC example. The number identifies a synthetic ticket."
  def run_sdlc(number \\ 41) when is_integer(number) and number > 0 do
    local(fn ->
      with {:ok, %{"status" => "passed"} = checkout} <- check(:koba),
           {:ok, version} <- sdlc_version(number),
           {:ok, current} <- run_profile(number, checkout, version),
           {:ok, result} <- correct(current, number, checkout),
           :ok <- SDLC.verify_checkout(checkout),
           :ok <- Continuation.track(result, "delivery", fn -> SDLC.deliver(result) end) do
        status(result["id"])
      else
        {:ok, _} -> {:error, :local_checks_failed}
        error -> error
      end
    end)
  end

  defp sdlc_version(number) do
    case read(SDLC.id(number)) do
      {:error, :not_found} -> {:ok, "original"}
      {:ok, %{"profile" => "sdlc", "steps" => [upload | _]}} -> {:ok, upload["input"]}
      {:ok, _} -> {:error, :revision_conflict}
      error -> error
    end
  end

  defp run_profile(number, checkout, version) do
    with {:ok, plan} <- Plan.validate(SDLC.plan(number, checkout, version), :sdlc),
         {:ok, snapshot} <- start_profile(plan) do
      finish(snapshot)
    end
  end

  defp correct(snapshot, number, checkout) do
    case snapshot["steps"] do
      [
        %{
          "id" => "upload",
          "input" => "original",
          "evidence" => %{"actual" => 3, "expected" => 2}
        },
        %{"status" => "passed"},
        _
      ] ->
        run_profile(number, checkout, "corrected")

      _ ->
        {:ok, snapshot}
    end
  end

  @doc "Run the fixed local profile. A changed input makes a new plan revision."
  def check(:koba), do: check(:koba, nil)
  def check(_), do: {:error, :unknown_profile}

  @doc "Associate the fixed check with a Koba ticket. The ticket never supplies commands."
  def check(:koba, number) when is_nil(number) or (is_integer(number) and number > 0) do
    local(fn ->
      with {:ok, inputs} <- Local.capture(),
           {:ok, plan} <- Plan.validate(Local.plan(inputs, number), :local),
           {:ok, snapshot} <- start_profile(plan) do
        run_checks(snapshot)
      end
    end)
  end

  def check(_, _), do: {:error, :unknown_profile}

  defp start_profile(plan) do
    case Agent.load(plan["id"]) do
      {:error, :not_found} ->
        admit(Agent.empty(plan["id"]), plan, nil)

      {:ok, record} ->
        previous = Projection.replay(record.events).plan
        revision = previous["revision"]
        updated = %{plan | "revision" => revision}

        cond do
          previous["profile"] != plan["profile"] ->
            {:error, :revision_conflict}

          previous["profile"] == "sdlc" and hd(previous["steps"])["input"] == "corrected" and
              hd(plan["steps"])["input"] == "original" ->
            {:error, :stale_revision}

          updated == previous ->
            view(record.events)

          true ->
            admit(record, %{plan | "revision" => revision + 1}, previous)
        end

      error ->
        error
    end
  end

  @doc "A stable local key for the repository and ticket number."
  def id(repository, number) do
    key = Projection.digest({String.downcase(repository), to_string(number)})
    "wf-" <> binary_part(key, 0, 60)
  end

  @doc "A small example with two independent checks and one join."
  def demo(repository \\ "example/app", number \\ 1) do
    checks =
      for part <- ~w(api web) do
        %{
          "id" => part,
          "kind" => "check",
          "repo" => repository,
          "needs" => [],
          "criteria" => [part],
          "input" => "v1",
          "expect" => "v1"
        }
      end

    join = %{
      "id" => "join",
      "kind" => "join",
      "repo" => repository,
      "needs" => ~w(api web),
      "criteria" => ["join"]
    }

    %{
      "id" => id(repository, number),
      "revision" => 1,
      "scope" => "Check the two parts of a local example.",
      "issue" => %{
        "repo" => repository,
        "number" => number,
        "title" => "Check both parts of the example."
      },
      "tree" => %{repository => "tree-v1"},
      "exclusions" => ["External delivery"],
      "questions" => %{},
      "acceptance" => %{
        "api" => "Check the API version.",
        "web" => "Check the web version.",
        "join" => "Both parts must pass."
      },
      "done" => ~w(api web join),
      "targets" => %{repository => "local"},
      "steps" => checks ++ [join]
    }
  end

  @doc "Check a plan and show the decisions without a read or a write."
  def preview(plan) do
    with {:ok, plan} <- Plan.validate(plan) do
      {:ok, Projection.snapshot(%{plan: plan, results: %{}, attempts: %{}})}
    end
  end

  @doc "Read the last committed revision of a ticket."
  def read(repository, number), do: read(id(repository, number))

  def read(id) do
    with {:ok, record} <- Agent.load(id), do: view(record.events)
  end

  @doc "Read all decisions in commit order, including replaced results."
  def history(id) do
    with {:ok, record} <- Agent.load(id), do: {:ok, record.events}
  end

  @doc "Commit a validated plan once. A new revision must follow the preceding one."
  def start(plan) do
    with {:ok, plan} <- Plan.validate(plan) do
      local(fn ->
        case Agent.load(plan["id"]) do
          {:error, :not_found} -> admit(Agent.empty(plan["id"]), plan, nil)
          {:ok, record} -> admit(record, plan, Projection.replay(record.events).plan)
          error -> error
        end
      end)
    end
  end

  defp admit(record, plan, previous) do
    current = if previous, do: previous["revision"], else: 0

    cond do
      previous && previous["profile"] != plan["profile"] ->
        {:error, :revision_conflict}

      plan == previous ->
        view(record.events)

      plan["revision"] < current ->
        {:error, :stale_revision}

      plan["revision"] == current ->
        {:error, :revision_conflict}

      plan["revision"] != current + 1 ->
        {:error, :revision_gap}

      true ->
        event = %{"kind" => "plan", "revision" => plan["revision"], "plan" => plan}
        decisions = Projection.replay(record.events ++ [event]) |> Projection.snapshot()
        rows = Enum.map(decisions["steps"], &Map.take(&1, ~w(id status reason policy)))
        commit(record, Map.put(event, "decisions", rows))
    end
  end

  @doc "Resume a plan until no check is ready. A failed branch does not stop other work."
  def run(plan) do
    with {:ok, snapshot} <- start(plan), do: run_checks(snapshot)
  end

  @doc """
  Run or resume a plan with a worker module. Only Koba code can choose the worker.
  Koba looks for the result of a lost step before it starts that step again.
  """
  def run(plan, options) do
    with {:ok, snapshot} <- start(plan), do: run_worker(snapshot, options)
  end

  # Save the request to run before the first claim. A restart can then find it.
  defp run_worker(snapshot, options, first \\ fn -> :ok end) do
    kind = "worker:" <> inspect(Keyword.fetch!(options, :worker))

    Continuation.track(snapshot, kind, fn ->
      with :ok <- first.(), do: resume(snapshot, options)
    end)
  end

  @doc false
  def resume(snapshot, options),
    do: local(fn -> Dispatch.run(snapshot["id"], snapshot["revision"], options) end)

  @doc "Look for the result of one unknown step again, then continue the plan."
  def reconcile(id, revision, step_id, options) do
    local(fn ->
      with {:ok, snapshot} <- read(id) do
        first = fn -> Dispatch.reconcile(id, revision, step_id, options) end
        run_worker(snapshot, options, first)
      end
    end)
  end

  defp run_checks(%{"worker" => _}), do: {:error, :worker_required}

  defp run_checks(%{"status" => "ready"} = snapshot),
    do: Continuation.track(snapshot, "checks", fn -> finish(snapshot) end)

  defp run_checks(snapshot), do: finish(snapshot)

  @doc false
  def resume(snapshot) do
    with {:ok, ^snapshot} <- read(snapshot["id"]), do: finish(snapshot)
  end

  defp finish(snapshot) do
    if Enum.any?(snapshot["steps"], &(&1["status"] == "ready")) do
      with {:ok, next} <- advance(snapshot["id"], snapshot["revision"]), do: finish(next)
    else
      with :ok <- Local.verify(snapshot), do: {:ok, snapshot}
    end
  end

  @doc "Commit at most one batch for the exact revision."
  def advance(id, revision) do
    on_revision(id, revision, [], fn record, snapshot ->
      steps =
        snapshot["steps"]
        |> Enum.filter(&(&1["status"] == "ready"))
        |> Enum.take(snapshot["workers"])

      if steps == [], do: {:ok, snapshot}, else: commit_batch(record, snapshot, steps, nil)
    end)
  end

  @doc "Try a failed check once. A duplicate request for the same attempt returns the current result."
  def retry(id, revision, step_id, attempt, options \\ [])
      when is_integer(attempt) and attempt > 0 do
    on_revision(id, revision, options, fn record, snapshot ->
      step = Enum.find(snapshot["steps"], &(&1["id"] == step_id))
      retry = %{"id" => step_id, "attempt" => attempt}

      cond do
        is_nil(step) ->
          {:error, :unknown_step}

        Enum.any?(record.events, &(&1["revision"] == revision and &1["retry"] == retry)) ->
          {:ok, snapshot}

        step["status"] != "failed" ->
          {:error, :not_failed}

        step["attempt"] != attempt ->
          {:error, :stale_attempt}

        Enum.any?(
          record.events,
          &(&1["retry"]["id"] == step_id and
                (&1["results"] || &1["claims"])[step_id]["key"] == step["key"])
        ) ->
          {:error, :retry_limit}

        options[:worker] ->
          first = fn -> Dispatch.retry(record, snapshot, step, retry, options) end
          run_worker(snapshot, options, first)

        true ->
          commit_batch(record, snapshot, [step], retry)
      end
    end)
  end

  defp on_revision(id, revision, options, work) do
    local(fn ->
      with {:ok, record} <- Agent.load(id),
           {:ok, snapshot} <- view(record.events) do
        cond do
          snapshot["revision"] != revision -> {:error, :stale_revision}
          snapshot["worker"] && !options[:worker] -> {:error, :worker_required}
          true -> with :ok <- Local.verify(snapshot), do: work.(record, snapshot)
        end
      end
    end)
  end

  defp local(work) do
    if ServerMode.on?(), do: {:error, :server_mode}, else: work.()
  end

  defp commit_batch(record, snapshot, steps, retry) do
    event = Scheduler.batch(snapshot, steps, retry)
    with :ok <- Local.verify(snapshot), do: commit(record, event)
  end

  defp commit(record, event) do
    case Agent.save(record, event) do
      {:ok, events} ->
        if Process.whereis(Koba.PubSub), do: Koba.Work.broadcast()
        view(events)

      {:error, :conflict} ->
        reconcile(record.agent.id, event)

      error ->
        error
    end
  end

  # A duplicate caller can find the exact decision already committed.
  defp reconcile(id, event) do
    with {:ok, record} <- Agent.load(id), {:ok, snapshot} <- view(record.events) do
      cond do
        snapshot["revision"] != event["revision"] -> {:error, :stale_revision}
        event in record.events -> {:ok, snapshot}
        true -> {:error, :conflict}
      end
    end
  end

  defp view(events), do: {:ok, events |> Projection.replay() |> Projection.snapshot()}
end
