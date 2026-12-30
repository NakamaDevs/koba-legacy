defmodule Koba.Workflow.Checks do
  @moduledoc """
  Runs the checks of step 9 of a ticket as a workflow (#140).

  The checks that do not need each other are steps of one plan. They work at the same time, inside the
  budget of `Koba.Workflow.CheckPool`, and one join needs all of them. A result is for one revision of
  the worktree. When step 9 starts again for the same revision, only a failed check runs again. The
  valid results stay, and each failed attempt stays in the history.

  The program of step 9 then gets the results in its input, and it does not run these commands a second
  time. When the repository states fewer than two independent check commands, or the plan is not
  valid, the program runs all commands itself, as before. The input and the message of the run say why.
  """

  alias Koba.{LocalJournal, Repo, Work, Workflow}
  alias Koba.Tasks.Catalog
  alias Koba.Workflow.{Agent, CheckPool, CheckWorker, Plan, Projection}

  @own "koba:checks"
  @setup "checks:setup"
  # The seconds of one command, when the step gives no longer limit.
  @limit 60 * 60
  # The bytes of the output of a failed check that the program of the step shows.
  @shown 1_200
  @rounds 150
  @pause 2_000
  @visits 20

  ## Step 9 of the runner

  @doc """
  Gives the input of the program of step 9. With a valid plan, this first runs the checks, and the input
  then has their results in `recorded`. `workflow` says how the checks ran, and why.
  """
  def before(_run, %{proof: %{"program_launch" => _}}, _programs, input), do: input

  def before(%{server: nil} = run, %{step: 9, kind: "program"} = attempt, programs, input) do
    id = Workflow.id(run.repository, run.number)

    CheckPool.enter(attempt.id)

    decision =
      try do
        decide(id, run, attempt, programs, input)
      rescue
        _ -> {:single, "The workflow of the checks stopped with an error."}
      catch
        _, _ -> {:single, "The workflow of the checks stopped with an error."}
      after
        CheckPool.leave(attempt.id)
      end

    case decision do
      {:graph, rows, commit} ->
        remember(id, attempt.id, %{"mode" => "graph", "commit" => commit})
        Map.merge(input, %{recorded: rows, workflow: %{mode: "graph"}})

      {:single, reason} ->
        remember(id, attempt.id, %{"mode" => "single", "reason" => reason})
        say(run, "Koba runs the checks one after the other. #{reason}")
        Map.put(input, :workflow, %{mode: "single", reason: reason})
    end
  end

  def before(_run, _attempt, _programs, input), do: input

  @doc "If the checks of this attempt work now, so its program did not start yet."
  def busy?(attempt), do: CheckPool.visiting?(attempt.id)

  defp decide(id, run, attempt, programs, input) do
    path = Path.join(run.clone, run.folder)

    with {:ok, commands} <- commands(run, programs, input),
         true <- CheckPool.alive?() || {:single, "The process for the checks does not run."},
         {:ok, commit} <- revision(path),
         timeout = timeout(attempt),
         {plan, descriptions} = plan(id, run, commands, commit, path, timeout),
         {:ok, plan} <- revise(plan),
         :ok <- describe(descriptions) do
      remember(id, attempt.id, %{"mode" => "graph", "commit" => commit})
      say(run, "Koba runs #{length(commands)} checks, #{plan["workers"]} at the same time.")
      deadline = System.monotonic_time(:second) + timeout * length(commands) + 60

      case graph(plan, attempt, deadline) do
        {:ok, snapshot, visit} ->
          case rows(snapshot, visit) do
            [] -> {:single, "The workflow gave no result."}
            rows -> {:graph, rows, commit}
          end

        {:error, reason} ->
          {:single, "The workflow of the checks did not run (#{inspect(reason)})."}
      end
    else
      {:single, _} = single -> single
      {:error, :cycle} -> {:single, "The plan of the checks is not valid: a check needs itself."}
      {:error, reason} -> {:single, "The plan of the checks is not valid (#{inspect(reason)})."}
      _ -> {:single, "The plan of the checks is not valid."}
    end
  end

  # The owner sees this on the page until the program of the step says something.
  defp say(run, text) do
    Work.update(run, message: text)
    :ok
  rescue
    _ -> :ok
  end

  defp timeout(attempt) do
    tool = Application.get_env(:koba, :work_limits, %{})[:tool] || @limit
    max(attempt.limit || 0, tool)
  end

  # A result is for a commit. Changes without a commit have no name, so they get no plan.
  defp revision(path) do
    with commit when is_binary(commit) <- CheckWorker.head(path),
         true <- commit =~ ~r/\A[0-9a-f]{40,64}\z/,
         {"", 0} <-
           Koba.Command.run(
             ["git", "-C", path, "--no-optional-locks", "status", "--porcelain"],
             timeout: 30
           ) do
      {:ok, commit}
    else
      {_, 0} -> {:single, "The worktree has changes without a commit."}
      _ -> {:single, "Koba could not read the revision of the worktree."}
    end
  end

  ## The check commands of a repository

  @doc """
  The independent check commands of step 9, each with the names of the checks that it needs. `programs`
  are the pairs of a part and a program, as the runner has them.
  """
  def commands(run, programs, input) do
    case all(run, programs, input) do
      {:single, _} = single -> single
      commands -> enough(commands)
    end
  end

  @doc "All check commands of step 9, also when there is only one. `Koba.Sandbox.TicketMachine` uses this."
  def all(run, [{".", @own}], input) do
    names = Enum.filter(input[:checks] || [], &is_binary/1)
    depends = depends(run.repository)

    for name <- names do
      needs =
        for other <- names,
            other != name,
            other == @setup or other in Map.get(depends, name, []),
            name != @setup,
            do: other

      %{
        name: name,
        part: ".",
        text: "mise run #{name}",
        argv: ["sh", "-c", ~s(exec nice -n 10 mise run "$1"), "koba", name],
        needs: needs
      }
    end
  end

  def all(_run, programs, _input) do
    if Enum.any?(programs, fn {_part, program} -> String.starts_with?(program, "koba:") end) do
      {:single, "A program of the step is not a check command of the repository."}
    else
      for {part, program} <- programs do
        %{
          name: if(part == ".", do: program, else: "#{part}: #{program}"),
          part: part,
          text: program,
          argv: ["sh", "-c", program],
          needs: []
        }
      end
    end
  end

  defp enough(commands) when length(commands) >= 2, do: {:ok, commands}

  defp enough(_),
    do: {:single, "The repository states fewer than two independent check commands."}

  # A task of mise can name the tasks that must end first.
  defp depends(repository) do
    row =
      Enum.find(
        Repo.all(Catalog),
        &(String.downcase(&1.repository) == String.downcase(repository))
      )

    for %{"name" => name, "depends" => [_ | _] = depends} <- (row && row.tasks) || [],
        into: %{},
        do: {name, Enum.filter(depends, &is_binary/1)}
  end

  ## The plan

  @doc """
  Makes the plan and the descriptions of its steps. Each command is one step, and the join needs all of
  them. `Koba.Workflow.Plan` must still check the plan.
  """
  def plan(id, run, commands, commit, path, timeout) do
    ids = identifiers(commands)

    descriptions =
      for command <- commands do
        description = %{
          "workflow" => id,
          "name" => command.name,
          "part" => command.part,
          "text" => command.text,
          "argv" => command.argv,
          "commit" => commit,
          "path" => path,
          "timeout" => timeout
        }

        Map.put(description, "key", CheckWorker.key(id, description))
      end

    steps =
      for {command, description} <- Enum.zip(commands, descriptions) do
        %{
          "id" => ids[command.name],
          "kind" => "check",
          "repo" => run.repository,
          "needs" => Enum.map(command.needs, &ids[&1]),
          "criteria" => [ids[command.name]],
          "input" => description["key"],
          "expect" => "exit 0"
        }
      end

    all = Enum.map(steps, & &1["id"])

    join = %{
      "id" => "join",
      "kind" => "join",
      "repo" => run.repository,
      "needs" => all,
      "criteria" => ["join"]
    }

    acceptance =
      for command <- commands, into: %{"join" => "All checks pass for the same revision."} do
        {ids[command.name], short("The command #{command.name} ends with status 0.")}
      end

    plan = %{
      "id" => id,
      "revision" => 1,
      "scope" => "Run the checks of step 9 for the revision of the worktree.",
      "issue" => %{
        "repo" => run.repository,
        "number" => run.number,
        "title" => short(String.trim("#{run.title}") <> " (#{run.number})")
      },
      "tree" => %{run.repository => commit},
      "exclusions" => [],
      "questions" => %{},
      "acceptance" => acceptance,
      "done" => all ++ ["join"],
      "targets" => %{run.repository => "local"},
      "workers" => CheckPool.budget(),
      "timeout_ms" => 5_000,
      "steps" => steps ++ [join]
    }

    {plan, descriptions}
  end

  # A step has a short identifier without the characters of a command.
  defp identifiers(commands) do
    {ids, _} =
      Enum.reduce(commands, {%{}, MapSet.new(["join"])}, fn command, {ids, taken} ->
        base =
          command.name
          |> String.replace(~r/[^a-zA-Z0-9_.-]+/, "-")
          |> String.trim("-")
          |> String.slice(0, 48)

        base = if base =~ ~r/\A[a-zA-Z0-9]/, do: base, else: "check" <> base

        id =
          Enum.find(Stream.map(0..64, &if(&1 == 0, do: base, else: "#{base}-#{&1}")), fn id ->
            not MapSet.member?(taken, id)
          end)

        {Map.put(ids, command.name, id), MapSet.put(taken, id)}
      end)

    ids
  end

  defp short(text) do
    text = String.replace(text, <<0>>, "")
    if byte_size(text) > 500, do: String.slice(text, 0, 120) <> "...", else: text
  end

  # The same plan keeps its revision and its results. A changed plan is the next revision.
  defp revise(plan) do
    case Workflow.history(plan["id"]) do
      {:error, :not_found} ->
        Plan.validate(plan)

      {:ok, events} ->
        previous = events |> Enum.filter(&(&1["kind"] == "plan")) |> List.last()
        previous = previous && previous["plan"]

        with %{"revision" => revision} <- previous,
             {:ok, same} <- Plan.validate(%{plan | "revision" => revision}) do
          if same == previous,
            do: {:ok, same},
            else: Plan.validate(%{plan | "revision" => revision + 1})
        else
          nil -> Plan.validate(plan)
          error -> error
        end

      error ->
        error
    end
  end

  defp describe(descriptions) do
    Enum.reduce_while(descriptions, :ok, fn description, :ok ->
      case CheckWorker.describe(description) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  ## The run of the plan

  defp graph(plan, attempt, deadline) do
    options = [worker: CheckWorker]

    with {:ok, snapshot} <- Workflow.start(plan),
         {:ok, visit} <- visit(snapshot, attempt.id),
         visit = again(snapshot, visit, attempt.id, options),
         {:ok, snapshot} <- Workflow.run(plan, options),
         {:ok, snapshot} <- settle(snapshot, options, deadline, 0) do
      {:ok, snapshot, visit}
    end
  end

  # One visit is one attempt of step 9. Its first look decides what repeats, also after a stop of Koba.
  defp visit(snapshot, attempt) do
    first = %{
      "revision" => snapshot["revision"],
      "at" => DateTime.utc_now(:second) |> DateTime.to_iso8601(),
      "kept" =>
        for(
          %{"kind" => "check", "status" => "passed"} = step <- snapshot["steps"],
          do: step["id"]
        ),
      "retry" =>
        for(
          %{"kind" => "check", "status" => "failed"} = step <- snapshot["steps"],
          do: [step["id"], step["attempt"]]
        ),
      "limit" => []
    }

    with {:ok, data} <-
           LocalJournal.update(:pilot, journal(snapshot["id"]), fn data ->
             visits = data["visits"] || %{}
             order = data["order"] || []

             if visits[attempt] do
               {:ok, data}
             else
               order = Enum.take(order ++ [attempt], -@visits)
               visits = visits |> Map.put(attempt, first) |> Map.take(order)
               {:ok, Map.merge(data, %{"visits" => visits, "order" => order})}
             end
           end) do
      {:ok, data["visits"][attempt]}
    end
  end

  # A failed check gets one more attempt for the same revision. The workflow refuses a third one.
  defp again(snapshot, visit, attempt, options) do
    limit =
      for [step, number] <- visit["retry"],
          visit["revision"] == snapshot["revision"],
          Workflow.retry(snapshot["id"], snapshot["revision"], step, number, options) ==
            {:error, :retry_limit},
          do: step

    if limit == visit["limit"] do
      visit
    else
      visit = %{visit | "limit" => limit}

      LocalJournal.update(:pilot, journal(snapshot["id"]), fn data ->
        {:ok, put_in(data, ["visits", attempt], visit)}
      end)

      visit
    end
  end

  # A command can work longer than one batch of the workflow. Its claim then has no result, and the
  # workflow looks for the record of the operation when the command ends.
  defp settle(snapshot, options, deadline, round) do
    steps = snapshot["steps"]
    open = Enum.filter(steps, &(&1["status"] in ~w(unknown running) and is_map(&1["claim"])))
    ready? = Enum.any?(steps, &(&1["status"] == "ready"))
    left = deadline - System.monotonic_time(:second)

    cond do
      open == [] and not ready? ->
        {:ok, snapshot}

      round >= @rounds or left <= 0 ->
        {:ok, snapshot}

      open == [] ->
        with {:ok, next} <- Workflow.resume(snapshot, options),
             do: settle(next, options, deadline, round + 1)

      true ->
        for step <- open, do: CheckPool.wait(step["claim"]["operation"], left * 1_000)
        Process.sleep(@pause)

        for step <- open,
            do: Workflow.reconcile(snapshot["id"], snapshot["revision"], step["id"], options)

        with {:ok, next} <- Workflow.read(snapshot["id"]),
             do: settle(next, options, deadline, round + 1)
    end
  end

  # What the program of step 9 gets. A step without a known result has no row, so the program runs it.
  defp rows(snapshot, visit) do
    Enum.flat_map(snapshot["steps"], fn
      %{"kind" => "check"} = step ->
        with {:ok, description} <- CheckWorker.description(step["input"]) do
          row = %{folder: description["part"], program: description["text"]}
          result(step, description, row, visit)
        else
          _ -> []
        end

      _ ->
        []
    end)
  end

  defp result(%{"status" => "blocked"}, _description, row, _visit),
    do: [Map.put(row, :skipped, true)]

  defp result(%{"evidence" => %{"operation" => operation}} = step, description, row, visit) do
    case CheckWorker.record(operation) do
      {:ok, %{"state" => "done", "outcome" => outcome} = record} ->
        status = if outcome == "passed", do: 0, else: positive(record["status"])

        [
          Map.merge(row, %{
            status: status,
            commit: description["commit"],
            attempt: step["attempt"],
            seconds: record["seconds"] || 0,
            kept: step["id"] in visit["kept"],
            reason: record["reason"],
            output: if(status == 0, do: "", else: tail(record["output"] || "", @shown))
          })
        ]

      _ ->
        []
    end
  end

  defp result(_step, _description, _row, _visit), do: []

  defp positive(status) when is_integer(status) and status in 1..255, do: status
  defp positive(_), do: 1

  defp tail(text, size) do
    all = byte_size(text)

    if all > size,
      do: text |> binary_part(all - size, size) |> String.replace_invalid(""),
      else: text
  end

  ## What the pages show

  defp journal(id), do: "wfc-" <> binary_part(Projection.digest({"visits", id}), 0, 60)

  defp remember(id, attempt, last) do
    last =
      Map.merge(last, %{
        "attempt" => attempt,
        "at" => DateTime.utc_now(:second) |> DateTime.to_iso8601()
      })

    LocalJournal.update(:pilot, journal(id), fn data -> {:ok, Map.put(data, "last", last)} end)
    if Process.whereis(Koba.PubSub), do: Work.broadcast()
    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  @doc """
  The checks of the last step 9 of a ticket, each with its status and with the reason that it ran, waited,
  repeated, or did not apply. This only reads.
  """
  def view(repository, number) do
    id = Workflow.id(repository, number)

    with true <- Process.whereis(Koba.Jido) != nil,
         {:ok, %{"last" => %{"mode" => mode} = last} = data} <-
           LocalJournal.read(:pilot, journal(id)) do
      base = %{
        "mode" => mode,
        "at" => last["at"],
        "reason" => last["reason"],
        "commit" => last["commit"],
        "status" => nil,
        "budget" => nil,
        "steps" => []
      }

      with "graph" <- mode,
           {:ok, record} <- Agent.load(id) do
        snapshot = record.events |> Projection.replay() |> Projection.snapshot()
        visit = (data["visits"] || %{})[last["attempt"]] || %{}
        earlier = earlier(record.events)

        {:ok,
         Map.merge(base, %{
           "status" => snapshot["status"],
           "budget" => snapshot["workers"],
           "steps" => Enum.map(snapshot["steps"], &line(&1, visit, earlier))
         })}
      else
        _ -> {:ok, base}
      end
    else
      _ -> {:error, :not_found}
    end
  rescue
    _ -> {:error, :not_found}
  catch
    _, _ -> {:error, :not_found}
  end

  # Each result that the worker gave, by step, with the newest one last.
  defp earlier(events) do
    worker = inspect(CheckWorker)

    for %{"results" => results} <- events,
        {id, %{"worker" => ^worker} = result} <- results do
      {id, result}
    end
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp line(%{"kind" => "join"} = step, _visit, _earlier) do
    why =
      case step["status"] do
        "passed" -> "All checks passed for the same revision."
        "blocked" -> "A check failed, so step 9 has no proof for this revision."
        "ready" -> "All results are present."
        _ -> "It waits for the result of each check."
      end

    %{
      "id" => step["id"],
      "kind" => "join",
      "name" => "All checks",
      "command" => nil,
      "part" => nil,
      "needs" => step["needs"],
      "status" => step["status"],
      "reason" => step["reason"],
      "why" => why,
      "attempt" => step["attempt"],
      "exit" => nil,
      "seconds" => nil,
      "at" => nil,
      "output" => nil,
      "attempts" => []
    }
  end

  defp line(step, visit, earlier) do
    description =
      case CheckWorker.description(step["input"]) do
        {:ok, description} -> description
        _ -> %{}
      end

    operation = step["evidence"] && step["evidence"]["operation"]
    record = found(operation)
    past = Enum.reject(Map.get(earlier, step["id"], []), &(&1["operation"] == operation))

    %{
      "id" => step["id"],
      "kind" => "check",
      "name" => description["name"] || step["id"],
      "command" => description["text"],
      "part" => description["part"],
      "needs" => step["needs"],
      "status" => step["status"],
      "reason" => step["reason"],
      "why" => why(step, visit),
      "attempt" => step["attempt"],
      "exit" => record["status"],
      "seconds" => record["seconds"],
      "at" => record["finished_at"],
      "output" => if(step["status"] == "failed", do: tail(record["output"] || "", @shown)),
      "attempts" => past |> Enum.take(-5) |> Enum.map(&past/1)
    }
  end

  defp found(nil), do: %{}

  defp found(operation) do
    case CheckWorker.record(operation) do
      {:ok, record} -> record
      _ -> %{}
    end
  end

  # A failed attempt stays as a record, also when a later attempt passed.
  defp past(result) do
    record = found(result["operation"])

    %{
      "attempt" => result["attempt"],
      "outcome" => result["outcome"],
      "reason" => result["reason"],
      "commit" => result["source"],
      "exit" => record["status"],
      "at" => record["finished_at"]
    }
  end

  defp why(step, visit) do
    id = step["id"]
    retried = Enum.find(visit["retry"] || [], &(List.first(&1) == id))

    cond do
      step["status"] == "blocked" ->
        "It did not start, because a check that it needs failed."

      step["status"] == "waiting" ->
        "It waits for a check that it needs."

      step["status"] in ~w(running unknown ready held) ->
        "It works now, or it waits for a free place."

      id in (visit["limit"] || []) ->
        "Koba did not run it again. It failed two times for the same revision."

      retried && step["attempt"] > List.last(retried) ->
        "Koba ran it again, because its last result for this revision was a failure."

      id in (visit["kept"] || []) ->
        "Koba did not run it again. Its result for this revision is valid."

      step["attempt"] > 1 ->
        "Koba started it again, because the first start gave no result."

      true ->
        "Koba ran it, because this revision had no result."
    end
  end
end
