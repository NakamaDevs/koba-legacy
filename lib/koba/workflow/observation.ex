defmodule Koba.Workflow.Observation do
  @moduledoc """
  Record a completed local verification from K23. Jido can recover the receipt
  from the committed attempt. No read, replay or report can run a check.
  """

  require Ecto.Query
  alias Koba.{Repo, ServerMode, Work}
  alias Koba.Work.{Attempt, Run}
  alias Koba.Workflow.{Agent, Projection}

  @namespace "koba/runner-checks"
  @graph [
    {"check:stories", []},
    {"security:secrets", []},
    {"verify:static", ["check:stories"]},
    {"verify:assets", ["verify:static"]},
    {"verify:test", ["verify:static", "verify:assets"]}
  ]
  # The check of a ticket (#155). `scripts/related.pl` runs the first three checks itself. It runs the
  # assets and all tests only when its rule asks for the wider set, so a run without them is complete.
  @related "verify:related"
  @optional ~w(verify:assets verify:test)
  @programs ["mise run verify", "mise run " <> @related]

  def read(repository, number) do
    with true <- Process.whereis(Koba.Jido) != nil,
         {:ok, run, attempt} <- latest(repository, number),
         {:ok, event} <- evidence(run, attempt),
         :ok <- current_source(attempt, event["revision"]),
         {:ok, %{events: [^event]}} <- Agent.load(event["id"], @namespace) do
      {:ok, explain(event)}
    else
      false -> {:error, :not_found}
      {:ok, _} -> {:error, :invalid_receipt}
      error -> error
    end
  end

  # Add the text for a reader. The stored receipt does not change.
  defp explain(event) do
    steps =
      for step <- event["steps"] do
        reason =
          case step["status"] do
            "passed" -> "The check passed."
            "failed" -> "The check failed."
            "blocked" -> "The check did not start."
          end

        Map.merge(step, %{"reason" => reason, "wake_at" => nil})
      end

    Map.merge(event, %{"steps" => steps, "wake_at" => nil})
  end

  defp current_source(attempt, revision) do
    newer =
      Ecto.Query.from(a in Attempt,
        where: a.run_id == ^attempt.run_id and a.position > ^attempt.position,
        where: a.step == 8 and a.state == "done" and not a.old and not is_nil(a.finished_at),
        where: fragment("(?->>'commit') IS DISTINCT FROM ?", a.proof, ^revision)
      )

    if Repo.exists?(newer), do: {:error, :stale_revision}, else: :ok
  end

  def record(%Run{id: id}, %Attempt{run_id: id, id: attempt_id}) do
    with true <- Process.whereis(Koba.Jido) != nil,
         %Run{} = run <- Work.get(id),
         %Attempt{} = attempt <- Repo.get(Attempt, attempt_id),
         {:ok, event} <- evidence(run, attempt) do
      store(event)
    else
      false -> {:error, :unavailable}
      nil -> {:error, :not_found}
      error -> error
    end
  rescue
    _ -> {:error, :unavailable}
  catch
    :exit, _ -> {:error, :unavailable}
  end

  # Rebuild a missing record from the saved result after a stop between the two writes.
  def recover do
    if not ServerMode.on?() and Process.whereis(Koba.Jido) do
      query =
        Ecto.Query.from(a in Attempt,
          join: r in Run,
          on: r.id == a.run_id,
          where: a.step == 9 and a.kind == "program" and not a.old and not is_nil(a.finished_at),
          where:
            is_nil(r.server) and
              fragment("jsonb_typeof(?->'programs'->0->'checks') = 'array'", a.proof),
          order_by: [desc: a.finished_at, desc: a.id],
          limit: 32,
          select: {r, a}
        )

      for {run, attempt} <- Repo.all(query), do: record(run, attempt)
    end
  end

  defp latest(repository, number) do
    run =
      Repo.one(
        Ecto.Query.from(r in Run,
          where: r.repository == ^repository and r.number == ^number,
          order_by: [desc: r.started_at, desc: r.id],
          limit: 1
        )
      )

    with %Run{} <- run,
         %Attempt{} = attempt <-
           Repo.one(
             Ecto.Query.from(a in Attempt,
               where: a.run_id == ^run.id and a.step == 9 and not a.old,
               order_by: [desc: a.position],
               limit: 1
             )
           ) do
      {:ok, run, attempt}
    else
      _ -> {:error, :not_found}
    end
  end

  defp store(event) do
    case Agent.load(event["id"], @namespace) do
      {:error, :not_found} ->
        case Agent.save(Agent.empty(event["id"]), event, @namespace) do
          {:ok, [_]} ->
            Work.broadcast()
            {:ok, event}

          {:error, :conflict} ->
            stored(event)

          error ->
            error
        end

      {:ok, %{events: [^event]}} ->
        {:ok, event}

      {:ok, _} ->
        {:error, :invalid_receipt}

      error ->
        error
    end
  end

  defp stored(event) do
    case Agent.load(event["id"], @namespace) do
      {:ok, %{events: [^event]}} -> {:ok, event}
      _ -> {:error, :invalid_receipt}
    end
  end

  defp evidence(%Run{server: nil} = run, %Attempt{kind: "program", step: 9, old: false} = attempt) do
    proof = if is_map(attempt.proof), do: attempt.proof, else: %{}
    source = proof["program_launch"]
    revision = proof["commit"]

    with %DateTime{} <- attempt.finished_at,
         true <- attempt.run_id == run.id and attempt.state in ["done", "failed"],
         [
           %{
             "folder" => ".",
             "program" => program,
             "checks" => rows,
             "status" => status
           }
         ]
         when program in @programs <- proof["programs"],
         true <- is_integer(status) and status in 0..255 and proof["status"] == status,
         true <- attempt.state == "done" == (status == 0),
         true <-
           proof["clean"] == true and valid_source?(run, attempt, source, revision, program),
         {:ok, steps} <- checks(rows, revision, status, graph(program, rows)) do
      id = "check-" <> binary_part(Projection.digest({run.id, attempt.id, revision}), 0, 58)

      {:ok,
       %{
         "id" => id,
         "kind" => "verification",
         "profile" => "runner",
         "source" => "local",
         "issue" => %{"repo" => run.repository, "number" => run.number},
         "run" => run.id,
         "attempt" => attempt.id,
         "revision" => revision,
         "tree" => %{run.repository => revision},
         "status" => if(status == 0, do: "passed", else: "failed"),
         "steps" => steps
       }}
    else
      nil -> {:error, :not_found}
      _ -> {:error, :invalid_receipt}
    end
  end

  defp evidence(_, _), do: {:error, :not_found}

  defp graph("mise run " <> @related, rows) when is_list(rows) do
    ran = for %{"name" => name} <- rows, do: name
    wide = Enum.reject(@graph, fn {name, _} -> name in @optional and name not in ran end)
    wide ++ [{@related, ["security:secrets", "verify:static"]}]
  end

  defp graph(_, _), do: @graph

  defp valid_source?(run, attempt, claim, revision, program) do
    is_map(claim) and is_map(claim["source"]) and
      is_binary(revision) and revision =~ ~r/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/ and
      claim["operation_id"] == attempt.id and claim["state"] == "claimed" and
      claim["programs"] == [%{"part" => ".", "command" => program}] and
      Map.take(claim["source"], ~w(repository branch clone folder server revision)) ==
        %{
          "repository" => run.repository,
          "branch" => run.branch,
          "clone" => run.clone,
          "folder" => run.folder,
          "server" => nil,
          "revision" => revision
        }
  end

  defp checks(rows, revision, status, graph) when is_list(rows) and length(rows) in 1..8 do
    names = Enum.map(graph, &elem(&1, 0))

    if Enum.all?(rows, &valid_row?(&1, revision, names)) do
      groups = Enum.group_by(rows, & &1["name"])

      steps =
        for {name, needs} <- graph do
          history = Map.get(groups, name, [])
          last = List.last(history)

          result =
            cond do
              is_nil(last) -> "blocked"
              last["status"] == 0 -> "passed"
              true -> "failed"
            end

          %{
            "id" => name,
            "needs" => needs,
            "attempt" => length(history),
            "status" => result,
            "evidence" => history
          }
        end

      all_passed = Enum.all?(steps, &(&1["status"] == "passed"))

      if Enum.all?(groups, &valid_attempts?/1) and (status != 0 or all_passed) do
        join = %{
          "id" => "join",
          "needs" => names,
          "attempt" => 1,
          "status" => if(status == 0, do: "passed", else: "failed"),
          "evidence" => %{"status" => status}
        }

        {:ok, steps ++ [join]}
      else
        {:error, :invalid_receipt}
      end
    else
      {:error, :invalid_receipt}
    end
  end

  defp checks(_, _, _, _), do: {:error, :invalid_receipt}

  defp valid_row?(row, revision, names) do
    is_map(row) and Map.keys(row) |> Enum.sort() == ~w(attempt commit name seconds status) and
      row["name"] in names and row["commit"] == revision and row["attempt"] in [1, 2] and
      is_integer(row["status"]) and row["status"] in 0..255 and
      is_integer(row["seconds"]) and row["seconds"] in 0..1_000_000
  end

  defp valid_attempts?({_name, [%{"attempt" => 1}]}), do: true

  defp valid_attempts?({name, [%{"attempt" => 1, "status" => 75}, %{"attempt" => 2}]}),
    do: name in ~w(verify:static verify:assets)

  defp valid_attempts?(_), do: false
end
