defmodule Koba.Work.Capacity do
  @moduledoc "The local heavy step budget and its limits. See K61."

  @ceiling 20
  @busy 80
  @profile_age 60_000
  @expiry 15_000

  def ceiling, do: @ceiling
  def expiry, do: @expiry

  def cores do
    # Erlang can have fewer schedulers than the computer has cores.
    case :erlang.system_info(:logical_processors_available) do
      cores when is_integer(cores) and cores > 0 -> cores
      _ -> System.schedulers_online()
    end
  end

  @doc "Keep only recent, calm observations of this computer."
  def profile(history, sample, now) do
    history = Enum.filter(history, fn {time, _load} -> now - time < @profile_age end)

    if sample[:processor] in 0..79 and is_number(sample[:load]) and sample.load >= 0 and
         sample[:memory] not in [:critical, :warning] and
         sample[:disk] not in [:critical, :warning] do
      Enum.take([{now, sample.load} | history], 12)
    else
      history
    end
  end

  @doc "Use the middle load of recent calm samples, with room for one task per core."
  def load_limit(history, cores) when length(history) < 3, do: 6 * cores

  def load_limit(history, cores) do
    loads = history |> Enum.map(&elem(&1, 1)) |> Enum.sort()
    count = length(loads)
    median = (Enum.at(loads, div(count - 1, 2)) + Enum.at(loads, div(count, 2))) / 2
    min(6 * cores, ceil(median + cores))
  end

  def memory(free, total)
      when is_integer(free) and free >= 0 and free <= total and is_integer(total) and total > 0 do
    cond do
      free * 100 < total * 5 -> :critical
      free * 100 < total * 15 -> :warning
      true -> :normal
    end
  end

  def memory(_, _), do: :unknown

  def disk(kib) when is_integer(kib) and kib >= 0 do
    cond do
      kib < 2 * 1024 * 1024 -> :critical
      kib < 8 * 1024 * 1024 -> :warning
      true -> :normal
    end
  end

  def disk(_), do: :unknown

  @doc "Only independent readings count. A cached reading can serve many callers."
  def observe(sample, previous) do
    state = previous && previous[:cpu_state]
    previous_busy = (previous && previous[:busy_samples]) || 0
    busy_samples = if sample[:processor] in @busy..100, do: min(3, previous_busy + 1), else: 0

    next =
      case sample[:processor] do
        _ when busy_samples == 3 -> :saturated
        busy when busy in 95..100 and state in [:spike, :saturated, :recovering] -> :saturated
        busy when busy in 95..100 -> :spike
        busy when busy in 90..94 and state in [:saturated, :recovering] -> :saturated
        busy when busy in 0..89 and state == :saturated -> :recovering
        _ -> :ready
      end

    Map.merge(sample, %{cpu_state: next, busy_samples: busy_samples})
  end

  @doc "The same decision for admission, the page and the API. Only local steps use the profile."
  def summary(sample, {places, highest}, working, waiting) do
    sample = fresh(sample)
    highest = highest || sample[:load_limit] || load_limit([], sample[:cores] || cores())
    maximum = places || @ceiling
    {target, cause} = sample |> budget(maximum, highest) |> reserve(sample, working)
    running = Enum.count(working, fn {run, _step} -> run.server == nil end)
    reserved = Koba.Work.Workload.reserved(working)

    %{
      maximum: maximum,
      automatic: is_nil(places),
      remote: remote(places || 1, working, waiting),
      target: target,
      cause: cause,
      running: running,
      waiting: Enum.count(waiting, &is_nil(&1.server)),
      available: max(0, target - running),
      age: sample[:age],
      # Seconds until the next measurement. Nil when no page or step asked for one.
      next_check: next_check(sample[:age]),
      memory_free: sample[:memory_free],
      disk_free: sample[:disk_free],
      reserved: reserved,
      samples: sample[:samples] || 0,
      duration_ms: sample[:duration_ms],
      cores: sample[:cores],
      processor: sample[:processor],
      load: sample[:load],
      load_limit: highest,
      memory: sample[:memory] || :unknown,
      disk: sample[:disk] || :unknown
    }
  end

  @doc """
  The same for agents. An agent mostly waits for its model and uses almost no processor, so the free processors do
  not limit how many work. Low memory, a full disk and a saturated processor still do. The heavy steps keep `summary/4`.
  """
  def agents(%{cause: :ready} = summary),
    do: %{summary | target: summary.maximum, available: max(0, summary.maximum - summary.running)}

  def agents(summary), do: summary

  @doc "The reading that lowers the limit to one, or nil. An explicit limit of one stays the reason."
  def limited(%{target: 1, maximum: maximum, cause: cause})
      when maximum > 1 and cause in [:unknown, :disk_warning, :memory_warning, :slow],
      do: cause

  def limited(_), do: nil

  def limit_text(:unknown), do: "this computer has no recent CPU reading"
  def limit_text(:disk_warning), do: "free disk space is low"
  def limit_text(:memory_warning), do: "free memory is low"
  def limit_text(:slow), do: "this computer responds slowly"

  defp remote(target, working, waiting) do
    running = Enum.frequencies_by(working, fn {run, _step} -> run.server end)
    queued = Enum.frequencies_by(waiting, & &1.server)
    servers = Map.keys(running) ++ Map.keys(queued)

    for server <- Enum.sort(Enum.uniq(servers)), server != nil do
      count = Map.get(running, server, 0)

      %{
        server: server,
        target: target,
        running: count,
        waiting: Map.get(queued, server, 0),
        available: max(0, target - count),
        measured: false
      }
    end
  end

  # A run can wait for the database lock after it reads the sample.
  defp fresh(%{measured_at: time} = sample) do
    elapsed = System.monotonic_time(:millisecond) - time
    if elapsed < @expiry, do: sample, else: %{age: div(elapsed, 1000)}
  end

  defp fresh(%{stale: true} = sample), do: Map.take(sample, [:age])
  defp fresh(sample), do: sample

  defp budget(sample, maximum, highest) do
    cpu = sample[:processor]
    load = sample[:load]

    cond do
      sample[:memory] == :critical -> {0, :memory}
      sample[:disk] == :critical -> {0, :disk}
      sample[:cpu_state] in [:saturated, :recovering] -> {0, sample.cpu_state}
      cpu not in 0..100 -> {1, :unknown}
      is_number(load) and load >= highest and cpu >= @busy -> {0, :load}
      sample[:memory] == :warning -> {1, :memory_warning}
      sample[:disk] == :warning -> {1, :disk_warning}
      is_integer(sample[:duration_ms]) and sample.duration_ms >= 3_000 -> {1, :slow}
      true -> {min(maximum, places(sample[:cores], cpu)), :ready}
    end
  end

  # The measured history of the heavy steps says how much memory and disk space one more step takes. When
  # that does not fit, only the work that runs goes on. Koba never stops running work for this.
  defp reserve({target, :ready}, sample, working) do
    case Koba.Work.Workload.fits(sample, working) do
      :ok -> {target, :ready}
      :memory -> {1, :memory_warning}
      :disk -> {1, :disk_warning}
    end
  end

  defp reserve(budget, _sample, _working), do: budget

  # The sampler measures every five seconds while somebody reads.
  defp next_check(age) when is_integer(age), do: max(0, 5 - age)
  defp next_check(_age), do: nil

  # Use two free logical processors per step. Keep one place for a short spike.
  defp places(cores, cpu) when is_integer(cores) and cores > 0,
    do: max(1, div(cores * (100 - cpu), 200))

  defp places(_, _), do: 1
end
