defmodule Koba.Work.Workload do
  @moduledoc """
  What the steps of each kind used in the past: time, memory and disk space. Koba measures each ended attempt
  on its own computer, keeps the numbers, and reserves from them before one more heavy step starts. A number
  that the computer did not give stays "not known". See K61.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Repo
  alias Koba.Work.{Heavy, WorkloadSample}

  # The newest samples of one kind of step that an estimate uses, and how many it needs.
  @window 20
  @enough 3
  # MiB that stay free after a reservation.
  @memory_floor 512
  @disk_floor 2048
  # Milliseconds that the estimates stay in memory.
  @age 60_000
  # Seconds in which a new step did not yet take its memory, so its reservation still counts.
  @young 120

  @doc "The free memory and disk space of now, as fields of a new attempt. Only for this computer."
  def started(%{server: nil}) do
    sample = Heavy.measure()
    [start_memory: sample[:memory_free], start_disk: sample[:disk_free]]
  end

  def started(_run), do: []

  @doc "Keeps what an ended attempt of this computer used. A failure of the database is not a failure of the step."
  def ended(%{server: nil}, %{finished_at: %DateTime{}} = attempt) do
    sample = Heavy.measure()
    seconds = max(attempt.worked || 0, DateTime.diff(attempt.finished_at, attempt.started_at))

    Repo.insert(%WorkloadSample{
      attempt_id: attempt.id,
      step: attempt.step,
      kind: attempt.kind,
      seconds: seconds,
      memory: used(attempt.start_memory, sample[:memory_free]),
      disk: used(attempt.start_disk, sample[:disk_free]),
      processor: sample[:processor],
      at: attempt.finished_at
    })

    :persistent_term.erase({__MODULE__, :estimates})
    :ok
  rescue
    _ -> :ok
  end

  def ended(_run, _attempt), do: :ok

  defp used(before, now) when is_integer(before) and is_integer(now), do: max(0, before - now)
  defp used(_before, _now), do: nil

  @doc """
  The usual numbers for each kind of step, from the newest samples: `%{{step, kind} => %{seconds:, memory:,
  disk:, samples:}}`. A kind with less than three samples has no estimate.
  """
  def estimates do
    now = System.monotonic_time(:millisecond)

    case :persistent_term.get({__MODULE__, :estimates}, nil) do
      {time, estimates} when now - time < @age ->
        estimates

      _ ->
        estimates = read()
        :persistent_term.put({__MODULE__, :estimates}, {now, estimates})
        estimates
    end
  end

  defp read do
    since = DateTime.add(DateTime.utc_now(:second), -30, :day)

    Repo.all(
      from(s in WorkloadSample, where: s.at >= ^since, order_by: [desc: s.at], limit: 2000)
    )
    |> Enum.group_by(&{&1.step, &1.kind})
    |> Enum.flat_map(fn {key, samples} ->
      samples = Enum.take(samples, @window)

      if length(samples) >= @enough,
        do: [
          {key,
           %{
             seconds: middle(samples, :seconds),
             memory: middle(samples, :memory),
             disk: middle(samples, :disk),
             samples: length(samples)
           }}
        ],
        else: []
    end)
    |> Map.new()
  rescue
    # The table is not there before the migration, and a page must not fail because of that.
    _ -> %{}
  end

  defp middle(samples, field) do
    case samples |> Enum.map(&Map.get(&1, field)) |> Enum.reject(&is_nil/1) |> Enum.sort() do
      [] -> nil
      values -> Enum.at(values, div(length(values), 2))
    end
  end

  @doc "The estimate for one kind of step, or nil."
  def estimate(step, kind), do: estimates()[{step, kind}]

  @doc "The largest memory and disk space that one heavy step usually takes, in MiB. Nil is not known."
  def typical do
    heavy = for {{step, kind}, estimate} <- estimates(), Heavy.heavy?(step, kind), do: estimate

    %{
      memory: heavy |> Enum.map(& &1.memory) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> nil end),
      disk: heavy |> Enum.map(& &1.disk) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> nil end)
    }
  end

  @doc """
  The MiB that the steps which started a moment ago will still take. `working` has `{run, step}` or
  `{run, step, started_at}`. Without a time, the step counts as young.
  """
  def reserved(working, now \\ DateTime.utc_now()) do
    estimates = estimates()

    young =
      for item <- working,
          {run, step, started} = with_time(item),
          run.server == nil,
          started == nil or DateTime.diff(now, started) < @young,
          estimate = estimates[{step, "program"}],
          estimate != nil,
          do: estimate

    %{
      memory: young |> Enum.map(&(&1.memory || 0)) |> Enum.sum(),
      disk: young |> Enum.map(&(&1.disk || 0)) |> Enum.sum()
    }
  end

  defp with_time({run, step}), do: {run, step, nil}
  defp with_time({run, step, started}), do: {run, step, started}

  @doc """
  If one more heavy step fits: `:ok`, or `:memory` or `:disk` when the free space minus the reservations is
  smaller than what a step usually takes. An unknown reading or no history gives `:ok`, and the other
  limits of `Koba.Work.Capacity` still apply.
  """
  def fits(sample, working) do
    typical = typical()
    reserved = reserved(working)

    cond do
      short?(sample[:memory_free], reserved.memory, typical.memory, @memory_floor) -> :memory
      short?(sample[:disk_free], reserved.disk, typical.disk, @disk_floor) -> :disk
      true -> :ok
    end
  end

  defp short?(free, reserved, need, floor) when is_integer(free) and is_integer(need),
    do: free - reserved - need < floor

  defp short?(_free, _reserved, _need, _floor), do: false

  @doc "The rows for a page: each kind of step with its usual time, memory and disk space."
  def view do
    for {{step, kind}, estimate} <- Enum.sort(estimates()) do
      Map.merge(estimate, %{step: step, kind: kind})
    end
  end
end
