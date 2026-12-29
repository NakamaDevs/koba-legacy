defmodule Koba.Sandbox.Worktree do
  @moduledoc """
  A measured trial on this computer: a new worktree at the revision of the candidate, and the test plan two
  times, cold and then warm. Each trial has its own folder, port, database name, and identity. The program
  gets no key of Koba, because `Koba.Command` keeps only a short list of variables.

  This is a process of the host, and not a guest. It gives no isolation of a virtual machine. The limits of
  the memory and of the storage are checks of what Koba measured after the run. Only the time limit stops a
  program. `Koba.Sandbox.Qemu` is the engine with a guest.

  The folder of a trial stays until `Koba.Sandbox.Comparisons.clean/1`, so the owner can look at it.
  """
  @behaviour Koba.Sandbox.Provider

  alias Koba.Command
  alias Koba.Sandbox.Provider

  @doc "The folder with the disposable worktrees of all comparisons. Only Koba makes folders here."
  def root, do: Path.join(to_string(:filename.basedir(:user_cache, "koba")), "sandbox")

  @doc "The folder of one trial."
  def folder(trial_id), do: Path.join([root(), String.slice(trial_id, 0, 64), trial_id])

  @doc "What the trials of a plan need: the clone, the revision of each candidate, and the task of mise."
  def prepare(key, %{clone: _, sources: _, task: _} = input),
    do: :persistent_term.put({__MODULE__, key}, input)

  def forget(key), do: :persistent_term.erase({__MODULE__, key})

  @impl true
  def run(trial) do
    key = String.slice(trial.id, 0, 64)
    %{clone: clone, sources: sources, task: task} = :persistent_term.get({__MODULE__, key})
    revision = Map.fetch!(sources, trial.candidate.id)
    folder = folder(trial.id)
    File.mkdir_p!(Path.dirname(folder))
    limit = max(div(trial.conditions.timeout_ms, 2_000), 1)

    {cold, made} =
      :timer.tc(fn -> git(clone, ["worktree", "add", "--detach", folder, revision]) end)

    case made do
      {_, 0} ->
        first = test(folder, task, trial, limit)
        warm = test(folder, task, trial, limit)
        disk = disk(folder)
        peak = Enum.max([first.peak, warm.peak] |> Enum.filter(& &1), fn -> nil end)

        measurements =
          Map.merge(Provider.measurements(), %{
            cold_us: cold,
            first_us: first.time,
            warm_us: warm.time,
            test_us: warm.time,
            peak_bytes: peak,
            cpu_us: warm.cpu,
            disk_bytes: disk
          })

        passed? = first.status == 0 and warm.status == 0

        over? =
          (is_integer(peak) and peak > trial.conditions.memory_bytes) or
            (is_integer(disk) and disk > trial.conditions.storage_bytes) or
            124 in [first.status, warm.status]

        %{
          status:
            cond do
              over? -> :limit
              passed? -> :passed
              true -> :failed
            end,
          conditions: trial.conditions,
          measurements: measurements,
          checks: [
            %{name: "#{task}, cold", passed: first.status == 0, status: first.status},
            %{name: "#{task}, warm", passed: warm.status == 0, status: warm.status}
          ],
          artifacts: [
            %{
              revision: revision,
              patch: trial.candidate.patch,
              folder: folder,
              output: warm.output
            }
          ]
        }

      {output, _} ->
        %{
          status: :failed,
          conditions: trial.conditions,
          measurements: Map.put(Provider.measurements(), :cold_us, cold),
          checks: [%{name: "Make the worktree", passed: false, status: nil}],
          artifacts: [
            %{revision: revision, patch: trial.candidate.patch, folder: nil, output: tail(output)}
          ]
        }
    end
  end

  # One run of the test plan. `time` of the system gives the memory and the processor time when it can.
  defp test(folder, "mise run " <> name, trial, limit) do
    env = [
      {"MISE_YES", "1"},
      {"NO_COLOR", "1"},
      {"MISE_TRUSTED_CONFIG_PATHS", folder},
      {"PORT", to_string(trial.port)},
      {"KOBA_SANDBOX_TRIAL", trial.id},
      {"KOBA_SANDBOX_DATABASE", trial.database},
      {"KOBA_SANDBOX_IDENTITY", trial.identity},
      {"KOBA_SANDBOX_SEED", to_string(trial.conditions.seed)}
    ]

    words = timed() ++ ["mise", "run", name]

    {time, {output, status}} =
      :timer.tc(fn -> Command.run(words, cd: folder, timeout: limit, env: env) end)

    %{time: time, status: status, output: tail(output), peak: peak(output), cpu: cpu(output)}
  end

  defp timed do
    case {:os.type(), File.exists?("/usr/bin/time")} do
      {{:unix, :darwin}, true} -> ["/usr/bin/time", "-l"]
      {{:unix, _}, true} -> ["/usr/bin/time", "-v"]
      _ -> []
    end
  end

  # macOS gives bytes, and GNU `time` gives kilobytes. Without the line, the value stays not known.
  defp peak(output) do
    cond do
      found = Regex.run(~r/^\s*(\d+)\s+maximum resident set size/m, output) ->
        String.to_integer(Enum.at(found, 1))

      found = Regex.run(~r/Maximum resident set size \(kbytes\): (\d+)/, output) ->
        String.to_integer(Enum.at(found, 1)) * 1024

      true ->
        nil
    end
  end

  defp cpu(output) do
    cond do
      found = Regex.run(~r/([\d.]+) real\s+([\d.]+) user\s+([\d.]+) sys/, output) ->
        seconds(Enum.at(found, 2)) + seconds(Enum.at(found, 3))

      found =
          Regex.run(
            ~r/User time \(seconds\): ([\d.]+)\s+System time \(seconds\): ([\d.]+)/,
            output
          ) ->
        seconds(Enum.at(found, 1)) + seconds(Enum.at(found, 2))

      true ->
        nil
    end
  end

  defp seconds(text) do
    case Float.parse(text) do
      {number, _} -> round(number * 1_000_000)
      :error -> 0
    end
  end

  @doc "The bytes of a folder on the disk, or nil when the computer gives no number."
  def disk(folder) do
    case Command.run(["du", "-sk", folder], timeout: 120) do
      {text, 0} ->
        case Integer.parse(String.trim(text)) do
          {kilobytes, _} -> kilobytes * 1024
          :error -> nil
        end

      _ ->
        nil
    end
  end

  defp tail(output) do
    text = Koba.Tasks.Checks.clean(output)
    size = min(byte_size(text), 1_500)
    text |> binary_part(byte_size(text) - size, size) |> String.replace_invalid("")
  end

  defp git(folder, arguments),
    do: Command.run(["git", "--no-optional-locks", "-C", folder | arguments], timeout: 300)
end
