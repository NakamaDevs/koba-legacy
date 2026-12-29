defmodule Koba.Work.Sampler do
  @moduledoc "Share one local measurement while a page or a heavy step needs it. See K61."
  use GenServer

  alias Koba.{Program, ServerMode}
  alias Koba.Tasks.Lanes
  alias Koba.Work.{Capacity, Heavy}

  @interval 5_000
  @idle 60_000
  @timeout 10_000
  @unknown %{processor: nil, load: nil}

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc "Return the cached reading. Never wait for a program."
  def read do
    if ServerMode.on?(), do: @unknown, else: GenServer.call(__MODULE__, :read, 100)
  catch
    :exit, _ -> @unknown
  end

  @impl true
  def init(options) do
    {:ok,
     %{
       measure: Keyword.get(options, :measure, &measure/0),
       sample: nil,
       profile: [],
       task: nil,
       demand: nil,
       timer: nil
     }}
  end

  @impl true
  def handle_call(:read, _from, state) do
    state = %{state | demand: now()}
    {:reply, current(state.sample), start(state)}
  end

  @impl true
  def handle_info(:refresh, state) do
    state = %{state | timer: nil}
    {:noreply, if(now() - state.demand < @idle, do: start(state), else: state)}
  end

  def handle_info({ref, sample}, %{task: %Task{ref: ref}} = state) when is_map(sample) do
    Process.demonitor(ref, [:flush])
    time = now()
    profile = Capacity.profile(state.profile, sample, time)

    sample =
      sample
      |> Capacity.observe(current(state.sample))
      |> Map.put(:samples, length(profile))
      |> Map.put(:load_limit, Capacity.load_limit(profile, sample[:cores] || Capacity.cores()))

    {:noreply, finish(%{state | sample: {time, sample}, profile: profile})}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{task: %Task{ref: ref}} = state),
    do: {:noreply, finish(%{state | sample: nil})}

  def handle_info({:timeout, ref}, %{task: %Task{ref: ref} = task} = state) do
    Task.shutdown(task, :brutal_kill)
    {:noreply, finish(%{state | sample: nil})}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp start(%{task: nil, timer: nil} = state) do
    task =
      Task.Supervisor.async_nolink(Koba.Work.Programs, fn ->
        started = now()
        sample = state.measure.()
        Map.put(sample, :duration_ms, now() - started)
      end)

    timer = Process.send_after(self(), {:timeout, task.ref}, @timeout)
    %{state | task: task, timer: timer}
  end

  defp start(state), do: state

  defp finish(state) do
    Process.cancel_timer(state.timer)
    %{state | task: nil, timer: Process.send_after(self(), :refresh, @interval)}
  end

  defp current(nil), do: @unknown

  defp current({time, sample}) do
    elapsed = now() - time

    sample =
      if elapsed < Capacity.expiry(), do: Map.put(sample, :measured_at, time), else: @unknown

    Map.put(sample, :age, div(elapsed, 1000))
  end

  defp now, do: System.monotonic_time(:millisecond)

  @doc "Read only the local computer. An unavailable sensor has no value."
  def measure do
    {memory, memory_free} = memory(:os.type())
    {disk, disk_free} = disk(Application.fetch_env!(:koba, :workspace))

    %{
      processor: Lanes.processor(),
      load: Heavy.load(),
      cores: Capacity.cores(),
      memory: memory,
      disk: disk,
      # In MiB, or nil when the computer does not say it. `Koba.Work.Workload` reserves from these.
      memory_free: memory_free,
      disk_free: disk_free
    }
  end

  # The memory of the computer in MiB. It does not change, so one read is enough.
  defp total_memory do
    case :persistent_term.get({__MODULE__, :memory}, nil) do
      nil ->
        with {text, 0} <- Program.cmd("/usr/sbin/sysctl", ["-n", "hw.memsize"]),
             {bytes, _} <- Integer.parse(String.trim(text)) do
          total = div(bytes, 1024 * 1024)
          :persistent_term.put({__MODULE__, :memory}, total)
          total
        else
          _ -> nil
        end

      total ->
        total
    end
  end

  defp memory({:unix, :darwin}) do
    with {text, 0} <- Program.cmd("/usr/bin/memory_pressure", ["-Q"]),
         [_, percent] <- Regex.run(~r/System-wide memory free percentage: (\d+)%/, text) do
      percent = String.to_integer(percent)
      total = total_memory()
      {Capacity.memory(percent, 100), total && div(total * percent, 100)}
    else
      _ -> {:unknown, nil}
    end
  end

  defp memory({:unix, :linux}) do
    with {:ok, text} <- File.read("/proc/meminfo"),
         [_, total] <- Regex.run(~r/^MemTotal:\s+(\d+) kB/m, text),
         [_, free] <- Regex.run(~r/^MemAvailable:\s+(\d+) kB/m, text) do
      free = String.to_integer(free)
      {Capacity.memory(free, String.to_integer(total)), div(free, 1024)}
    else
      _ -> {:unknown, nil}
    end
  end

  defp memory(_), do: {:unknown, nil}

  defp disk(workspace) do
    with {text, 0} <- Program.cmd("/bin/df", ["-Pk", workspace]),
         [_, row] <- String.split(text, "\n", trim: true),
         [_, _, _, free | _] <- String.split(row),
         {kib, ""} <- Integer.parse(free) do
      {Capacity.disk(kib), div(kib, 1024)}
    else
      _ -> {:unknown, nil}
    end
  end
end
