defmodule Koba.Sandbox.MachineTrial do
  @moduledoc """
  A measured trial in its own virtual machine. See `docs/specs/k118-machine-for-each-ticket.md`.

  Each trial gets a new machine from the image, with its own kernel, disk, ports, and database server. Koba
  copies the files of the revision into the guest, and runs the test plan two times, cold and then warm. Then
  it lets the machine sleep, wakes it, and removes it with its disk. The trial has a line in
  `work_environments` while its machine lives.

  The numbers are measurements: the time to create, to sleep, and to wake, the used memory of the guest
  before the first run, the growth of the disk of the guest, and the free space of the host that came back
  after the removal. The free space of a busy host also changes for other reasons, so a number that is not
  above zero stays not known.

  With the engine smolvm, the machine comes from the prepared image of the repository, which has the tools
  of `mise.toml` and PostgreSQL. See `Koba.Sandbox.Images`. The result has the image in `:image`, or the
  text that says why there is none. Another image must have the tools of the test plan. Without them, the
  checks fail, and the report says so.
  """
  @behaviour Koba.Sandbox.Provider

  alias Koba.Command
  alias Koba.Sandbox.{Images, Machines, Provider}

  @doc """
  What the trials of a plan need: the repository, the clone, the revisions, and the task of mise. With the
  engine smolvm, this also makes the prepared image of each revision ready. A build takes minutes, so it is
  here and not in the time of a trial.
  """
  def prepare(key, %{repository: repository, clone: clone, sources: sources, task: _} = input) do
    images =
      for {_, revision} <- sources, uniq: true, into: %{} do
        case Images.ensure(repository, clone, revision) do
          {:ok, image} -> {revision, image}
          {:error, text} -> {revision, text}
        end
      end

    :persistent_term.put({__MODULE__, key}, Map.put(input, :images, images))
  end

  def forget(key), do: :persistent_term.erase({__MODULE__, key})

  @impl true
  def run(trial) do
    key = String.slice(trial.id, 0, 64)
    input = :persistent_term.get({__MODULE__, key})
    revision = Map.fetch!(input.sources, trial.candidate.id)
    conditions = trial.conditions
    memory = conditions.memory_bytes |> div(1_048_576) |> max(512) |> min(16_384)
    limits = [memory_mib: memory, cpu: conditions.cpu |> max(1) |> min(8)]

    # With smolvm, the machine comes from the prepared image of the repository.
    built = input.images[revision]
    image = if is_map(built), do: built

    {cold, made} =
      :timer.tc(fn ->
        Machines.create(input.repository, conditions.ticket, limits ++ [image: image])
      end)

    case made do
      {:ok, row} ->
        try do
          row.slot
          |> measured(input, revision, trial, cold, image)
          |> Map.put(:image, built)
        after
          Machines.remove(row.slot)
        end

      {:error, text} ->
        failed(trial, revision, cold, "Make the machine", text)
    end
  end

  defp measured(slot, input, revision, trial, cold, image) do
    limit = max(div(trial.conditions.timeout_ms, 2_000), 1)

    # A prepared image has Git, so the history goes in also. Its services start before the plan.
    copied =
      if image,
        do: with(:ok <- Machines.put(slot, input.clone, revision), do: Machines.services(slot)),
        else: copy(slot, input.clone, revision)

    case copied do
      :ok ->
        idle = guest(slot, ["sh", "-c", "free -b | awk '/^Mem:/ {print $3}'"])
        before = disk(slot)
        first = test(slot, input.task, trial, limit)
        warm = test(slot, input.task, trial, limit)
        grown = disk(slot)
        {sleep, slept} = :timer.tc(fn -> Machines.sleep(slot) end)
        {wake, woke} = :timer.tc(fn -> Machines.wake(slot) end)
        free = free()
        removed = Machines.remove(slot)
        recovered = if removed == :ok and is_integer(free), do: positive(free() - free)

        measurements =
          Map.merge(Provider.measurements(), %{
            cold_us: cold,
            first_us: first.time,
            warm_us: warm.time,
            test_us: warm.time,
            idle_bytes: idle,
            disk_bytes: if(is_integer(before) and is_integer(grown), do: max(grown - before, 0)),
            sleep_us: if(match?({:ok, _}, slept), do: sleep),
            wake_us: if(match?({:ok, _}, woke), do: wake),
            isolation: 1,
            recovered_bytes: recovered
          })

        over? =
          (is_integer(measurements.disk_bytes) and
             measurements.disk_bytes > trial.conditions.storage_bytes) or
            124 in [first.status, warm.status]

        %{
          status:
            cond do
              over? -> :limit
              first.status == 0 and warm.status == 0 -> :passed
              true -> :failed
            end,
          conditions: trial.conditions,
          measurements: measurements,
          checks: [
            %{name: "#{input.task}, cold", passed: first.status == 0, status: first.status},
            %{name: "#{input.task}, warm", passed: warm.status == 0, status: warm.status}
          ],
          artifacts: [
            %{revision: revision, patch: trial.candidate.patch, folder: nil, output: warm.output}
          ]
        }

      {:error, text} ->
        failed(trial, revision, cold, "Copy the revision into the machine", text)
    end
  end

  # The files of the revision, without the history and without a file that is not in Git.
  defp copy(slot, clone, revision) do
    file = Path.join(System.tmp_dir!(), "koba-trial-#{System.unique_integer([:positive])}.tar")

    try do
      with {_, 0} <-
             Command.run(
               ["git", "--no-optional-locks", "-C", clone, "archive", "-o", file, revision],
               timeout: 300
             ),
           {:ok, _, 0} <- Machines.command(slot, ["sh", "-c", ~s(mkdir -p "$HOME/work")]),
           {:ok, _, 0} <-
             Machines.command(slot, ["sh", "-c", ~s(tar -x -C "$HOME/work")],
               input: file,
               timeout: 300
             ) do
        :ok
      else
        {:ok, output, status} -> {:error, "status #{status}: #{tail(output)}"}
        {:error, text} -> {:error, text}
        {output, status} -> {:error, "git archive, status #{status}: #{tail(output)}"}
      end
    after
      File.rm(file)
    end
  end

  # The task is `mise run NAME`, as `Koba.Work.StepsFile.task?/1` permits it. A login shell finds mise.
  defp test(slot, task, trial, limit) do
    # In a machine from a prepared image, the revision and the tools belong to the user of the checks.
    words =
      Machines.as_user(
        ["env", "PORT=#{trial.port}", "KOBA_SANDBOX_TRIAL=#{trial.id}"] ++
          ["KOBA_SANDBOX_SEED=#{trial.conditions.seed}", "MISE_YES=1", "NO_COLOR=1"] ++
          [
            "sh",
            "-lc",
            ~s(cd "$HOME/work" && export MISE_TRUSTED_CONFIG_PATHS="$HOME/work" && exec "$@"),
            "koba-trial" | String.split(task)
          ]
      )

    {time, result} = :timer.tc(fn -> Machines.command(slot, words, timeout: limit) end)

    case result do
      {:ok, output, status} -> %{time: time, status: status, output: tail(output)}
      {:error, text} -> %{time: time, status: 1, output: text}
    end
  end

  # The used bytes of the disk of the guest.
  defp disk(slot), do: guest(slot, ["sh", "-c", "df -B1 --output=used / | tail -1"])

  defp guest(slot, words) do
    with {:ok, output, 0} <- Machines.command(slot, words, timeout: 30),
         {number, _} <- Integer.parse(String.trim(output)) do
      number
    else
      _ -> nil
    end
  end

  # The free bytes of the disk of the host that has the machines.
  defp free do
    with {text, 0} <- Command.run(["df", "-k", Koba.Work.home()], timeout: 30),
         [_, line | _] <- String.split(text, "\n"),
         [_, _, _, free | _] <- String.split(line),
         {kilobytes, ""} <- Integer.parse(free) do
      kilobytes * 1024
    else
      _ -> nil
    end
  end

  defp positive(bytes) when is_integer(bytes) and bytes > 0, do: bytes
  defp positive(_bytes), do: nil

  defp failed(trial, revision, cold, name, text) do
    %{
      status: :failed,
      conditions: trial.conditions,
      measurements: Map.put(Provider.measurements(), :cold_us, cold),
      checks: [%{name: name, passed: false, status: nil}],
      artifacts: [
        %{revision: revision, patch: trial.candidate.patch, folder: nil, output: tail(text)}
      ]
    }
  end

  defp tail(output) do
    text = Koba.Tasks.Checks.clean(output)
    size = min(byte_size(text), 1_500)
    text |> binary_part(byte_size(text) - size, size) |> String.replace_invalid("")
  end
end
