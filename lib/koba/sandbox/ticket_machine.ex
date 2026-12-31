defmodule Koba.Sandbox.TicketMachine do
  @moduledoc """
  The virtual machine of the steps of a ticket. See `docs/specs/k118-machine-for-each-ticket.md`.

  With the setting `checks_place` at `machine`, the check commands of step 9 run in a machine, and not on
  the computer of Koba. These are the checks that Koba itself runs. Without the setting, nothing changes.
  The session of an agent always works in the worktree. It does not work in a machine.

  Koba makes the machine at the first such step of the ticket, from the prepared image of the repository.
  It puts the revision of the worktree in, starts the services, and runs each command there. The program
  of the step gets the results in `recorded`, as from `Koba.Workflow.Checks`, so it does not run these
  commands a second time. Then the machine sleeps. The next step wakes it, and its build files are there.
  The end of the ticket, done or stopped, removes the machine with its line.

  When the computer does not have the memory or the disk for a new machine, the step waits, and the message
  of the run says for what. When Koba cannot use a machine for another reason, the checks run on the
  computer of Koba, and the message of the run says why.
  """

  alias Koba.{Command, Work}
  alias Koba.Sandbox.{Images, Machines}
  alias Koba.Workflow.{CheckPool, Checks, CheckWorker}

  require Logger

  # The seconds of one command, when the step gives no longer limit.
  @limit 60 * 60
  # The bytes of the output of a failed check that the program of the step shows.
  @shown 1_200
  @memory 4096
  @cpu 4

  @doc "If the check programs of a ticket run in a machine."
  def on?, do: Work.setting().checks_place == "machine"

  @doc """
  Runs the check commands of step 9 in the machine of the ticket. Gives `{:machine, input}` with the
  results in `recorded`, or `:host` when the commands must run on the computer of Koba.
  """
  def checks(_run, %{proof: %{"program_launch" => _}}, _programs, _input), do: :host

  def checks(%{server: nil} = run, %{step: 9, kind: "program"} = attempt, programs, input) do
    if on?() do
      CheckPool.enter(attempt.id)

      try do
        case run(run, attempt, programs, input) do
          {:ok, rows} ->
            {:machine, Map.merge(input, %{recorded: rows, workflow: %{mode: "machine"}})}

          {:host, reason} ->
            say(run, "Koba runs the checks on this computer, and not in a machine. #{reason}")
            :host
        end
      rescue
        error ->
          Logger.warning("The machine of a ticket failed: #{Exception.message(error)}")
          :host
      after
        CheckPool.leave(attempt.id)
      end
    else
      :host
    end
  end

  def checks(_run, _attempt, _programs, _input), do: :host

  @doc "Removes the machine of the steps of a run that ended. A second call does nothing."
  def ended(%{id: id}) do
    Machines.remove_of_run(id)
    :ok
  rescue
    _ -> :ok
  end

  def ended(_), do: :ok

  defp run(run, attempt, programs, input) do
    path = Path.join(run.clone, run.folder)

    limit =
      max(attempt.limit || 0, Application.get_env(:koba, :work_limits, %{})[:tool] || @limit)

    with {:ok, commands} <- commands(run, programs, input),
         {:ok, commit} <- revision(path),
         {:ok, row} <- machine(run, path, commit, limit),
         :ok <- ready(row, path, commit) do
      say(run, "Koba runs #{length(commands)} checks in the machine #{Machines.machine(row)}.")
      rows = each(commands, row.slot, commit, limit, [])
      # Between two steps, the machine uses no memory and no processor time.
      Machines.sleep(row.slot)
      {:ok, rows}
    end
  end

  defp commands(run, programs, input) do
    case Checks.all(run, programs, input) do
      [_ | _] = commands -> {:ok, commands}
      [] -> {:host, "The step has no check command."}
      {:single, reason} -> {:host, reason}
    end
  end

  # A result is for a commit. Changes without a commit are not in the machine.
  defp revision(path) do
    with commit when is_binary(commit) <- CheckWorker.head(path),
         true <- commit =~ ~r/\A[0-9a-f]{40,64}\z/,
         {"", 0} <-
           Command.run(["git", "-C", path, "--no-optional-locks", "status", "--porcelain"],
             timeout: 30
           ) do
      {:ok, commit}
    else
      {_, 0} -> {:host, "The worktree has changes without a commit."}
      _ -> {:host, "Koba could not read the revision of the worktree."}
    end
  end

  # The machine of the ticket. The first step makes it, and a newer run of the same ticket takes it.
  defp machine(run, path, commit, limit) do
    case Machines.of_ticket(run.repository, run.number) do
      nil ->
        if Machines.engine() == nil do
          {:host, Machines.none()}
        else
          say(run, "Koba makes the image of the repository ready.")

          case Images.ensure(run.repository, path, commit) do
            {:ok, image} -> make(run, image, System.monotonic_time(:second) + limit)
            {:error, text} -> {:host, text}
          end
        end

      row ->
        {:ok, Machines.own(row, run)}
    end
  end

  defp make(run, image, deadline) do
    settings = Application.get_env(:koba, :ticket_machine, [])

    options = [
      image: image,
      run_id: run.id,
      memory_mib: settings[:memory_mib] || @memory,
      cpu: settings[:cpu] || @cpu
    ]

    case Machines.create(run.repository, to_string(run.number), options) do
      {:ok, row} ->
        {:ok, row}

      {:error, text} ->
        cond do
          not Machines.no_room?(text) ->
            {:host, text}

          System.monotonic_time(:second) >= deadline ->
            {:host, "The computer had no room for a machine until the time limit of the step."}

          # The owner stopped the ticket while it waited.
          match?(%{finished_at: %DateTime{}}, Work.get(run.id)) ->
            {:host, "The ticket ended."}

          true ->
            # The page Computers and the ticket show this text.
            say(run, text)
            Process.sleep(Application.get_env(:koba, :machine_wait, 15_000))
            make(run, image, deadline)
        end
    end
  end

  defp ready(row, path, commit) do
    with :ok <- Machines.put(row.slot, path, commit),
         :ok <- Machines.services(row.slot) do
      :ok
    else
      {:error, text} -> {:host, "The machine is not ready: #{text}"}
    end
  end

  defp each([], _slot, _commit, _limit, rows), do: Enum.reverse(rows)

  defp each([command | rest], slot, commit, limit, rows) do
    script =
      ~s(cd "$HOME/work/$1" && export MISE_TRUSTED_CONFIG_PATHS="$HOME/work" && exec sh -c "$2")

    words = Machines.as_user(["env", "MISE_YES=1", "NO_COLOR=1", "sh", "-lc", script, "koba"])
    row = %{folder: command.part, program: command.text, place: "machine"}
    started = System.monotonic_time(:second)

    case Machines.command(slot, words ++ [command.part, command.text], timeout: limit) do
      {:ok, output, status} ->
        row =
          Map.merge(row, %{
            status: status,
            commit: commit,
            attempt: 1,
            seconds: System.monotonic_time(:second) - started,
            kept: false,
            reason: nil,
            output: if(status == 0, do: "", else: tail(output))
          })

        # Nothing works without the setup, so the other checks do not start.
        if status != 0 and command.name == "checks:setup",
          do: Enum.reverse(rows, [row | Enum.map(rest, &skipped/1)]),
          else: each(rest, slot, commit, limit, [row | rows])

      # The engine gave no result. The program of the step runs this command and the next ones.
      {:error, _} ->
        Enum.reverse(rows)
    end
  end

  defp skipped(command),
    do: %{folder: command.part, program: command.text, place: "machine", skipped: true}

  defp tail(output) do
    text = Koba.Tasks.Checks.clean(output)
    size = min(byte_size(text), @shown)
    text |> binary_part(byte_size(text) - size, size) |> String.replace_invalid("")
  end

  # The owner sees this on the page until the program of the step says something.
  defp say(run, text) do
    Work.update(run, message: text)
    :ok
  rescue
    _ -> :ok
  end
end
