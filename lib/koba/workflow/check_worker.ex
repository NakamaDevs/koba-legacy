defmodule Koba.Workflow.CheckWorker do
  @moduledoc """
  Runs one check command of a ticket in its worktree, for `Koba.Workflow`.

  Each operation has one record in the local journal. The record has the exit status, the end of the
  output, the revision of the worktree, and the time. A known result never runs again: `run/2` gives
  the record. After a new start of Koba, `lookup/1` reads the same record.

  A step of a plan has no path and no command. It has only the key of a description that Koba code
  saved with `describe/1`.
  """

  @behaviour Koba.Workflow.Worker

  alias Koba.{Command, LocalJournal, Work}
  alias Koba.Workflow.{CheckPool, Projection}

  # The bytes of the output that a record keeps.
  @output 4_000
  @git 30

  ## The description of a check

  @doc "The key of a description. The step has it in `input`."
  def key(workflow, description),
    do: Projection.digest({workflow, Map.take(description, ~w(part text commit path))})

  @doc "Saves what a step runs. The plan never has this."
  def describe(%{"key" => key} = description) do
    with {:ok, _} <- LocalJournal.update(:pilot, id("spec", key), fn _ -> {:ok, description} end),
         do: :ok
  end

  @doc "The description of a step, from the `input` of the step."
  def description(key) when is_binary(key), do: LocalJournal.read(:pilot, id("spec", key))
  def description(_), do: {:error, :not_found}

  @doc "The record of an operation."
  def record(operation) when is_binary(operation),
    do: LocalJournal.read(:pilot, id("operation", operation))

  def record(_), do: {:error, :not_found}

  defp id(kind, key), do: "wfc-" <> binary_part(Projection.digest({kind, key}), 0, 60)

  ## The contract of a worker

  @impl true
  def run(step, operation) do
    case record(operation) do
      {:ok, %{"state" => "done"} = record} ->
        reply(record)

      _ ->
        with true <- CheckPool.alive?(),
             {:ok, description} <- description(step["input"]) do
          queued(step, operation, description)
          CheckPool.run(operation, fn -> execute(step, operation, description) end)
        else
          {:error, :not_found} ->
            reason = "Koba has no command for this check."
            finish(base(step, operation, %{}), "failed", nil, reason, "")

          # No effect and no result. The lookup then finds no record.
          _ ->
            :lost
        end
    end
  end

  @impl true
  def lookup(operation) do
    case record(operation) do
      {:ok, %{"state" => "done"} = record} ->
        {:ok, reply(record)}

      {:ok, %{"instance" => instance}} ->
        cond do
          instance == CheckPool.instance() ->
            if CheckPool.has?(operation), do: :unavailable, else: :not_found

          # The program ends with the Koba that started it.
          running?(instance) ->
            :unavailable

          true ->
            :not_found
        end

      {:error, :not_found} ->
        :not_found

      _ ->
        :unavailable
    end
  end

  defp reply(%{"outcome" => "passed"}), do: :passed
  defp reply(%{"reason" => reason}), do: {:failed, reason}

  defp running?(instance) do
    with [pid, _token] <- String.split(to_string(instance), ":"),
         true <- pid =~ ~r/\A[0-9]+\z/ do
      match?({_, 0}, Command.run(["kill", "-0", pid], timeout: 5))
    else
      _ -> false
    end
  end

  ## One command

  defp base(step, operation, description) do
    %{
      "operation" => operation,
      "step" => step["id"],
      "name" => description["name"],
      "part" => description["part"],
      "text" => description["text"],
      "commit" => description["commit"],
      "workflow" => description["workflow"],
      "instance" => CheckPool.instance()
    }
  end

  defp queued(step, operation, description) do
    record = Map.merge(base(step, operation, description), %{"state" => "queued", "at" => now()})

    save(operation, fn
      %{"state" => "done"} = done -> done
      _ -> record
    end)
  end

  defp execute(step, operation, description) do
    record = base(step, operation, description)
    started = System.monotonic_time(:second)
    record = Map.merge(record, %{"state" => "running", "at" => now(), "started_at" => now()})
    save(operation, fn _ -> record end)

    path = description["path"]
    folder = Path.expand(Path.join(path, description["part"] || "."))
    commit = description["commit"]

    {outcome, status, reason, output} =
      cond do
        not File.dir?(folder) ->
          {"failed", nil, "The folder #{description["part"]} is not in the worktree.", ""}

        head(path) != commit ->
          {"failed", nil, "The worktree is not on the revision of the plan.", ""}

        true ->
          {output, status} =
            Command.run(description["argv"],
              cd: folder,
              timeout: description["timeout"],
              env: environment(path)
            )

          judge(status, output, head(path) == commit, description["timeout"])
      end

    seconds = System.monotonic_time(:second) - started
    finish(Map.put(record, "seconds", seconds), outcome, status, reason, output)
  end

  defp judge(0, output, true, _limit),
    do: {"passed", 0, "The command ended with status 0.", output}

  defp judge(_status, output, false, _limit),
    do: {"failed", nil, "The revision of the worktree changed during the check.", output}

  defp judge(124, output, true, limit),
    do: {"failed", 124, "The command did not end in #{limit} seconds.", output}

  defp judge(status, output, true, _limit),
    do: {"failed", status, "The command ended with status #{status}.", output}

  # The same variables that `priv/work/program.pl` gives to a program in a worktree.
  defp environment(path) do
    Work.environment() ++
      [
        {"MISE_TRUSTED_CONFIG_PATHS", path},
        {"MISE_YES", "1"},
        {"NO_COLOR", "1"},
        {"GIT_TERMINAL_PROMPT", "0"}
      ]
  end

  @doc "The commit of a worktree, or nil."
  def head(path) do
    case Command.run(["git", "-C", path, "rev-parse", "HEAD"], timeout: @git) do
      {output, 0} -> String.trim(output)
      _ -> nil
    end
  end

  defp finish(record, outcome, status, reason, output) do
    output = Koba.Tasks.Checks.clean(output)
    size = byte_size(output)

    output =
      if size > @output,
        do: output |> binary_part(size - @output, @output) |> String.replace_invalid(""),
        else: output

    record =
      Map.merge(record, %{
        "state" => "done",
        "outcome" => outcome,
        "status" => status,
        "reason" => reason,
        "output" => output,
        "finished_at" => now()
      })

    # The first result stays. A second process with the same operation gets it.
    case save(record["operation"], fn
           %{"state" => "done"} = done -> done
           _ -> record
         end) do
      {:ok, saved} -> reply(saved)
      _ -> reply(record)
    end
  end

  defp save(operation, change),
    do: LocalJournal.update(:pilot, id("operation", operation), &{:ok, change.(&1)})

  defp now, do: DateTime.utc_now(:second) |> DateTime.to_iso8601()
end
