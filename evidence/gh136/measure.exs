# Run with MIX_ENV=test mise exec -- mix run --no-start --no-compile evidence/gh136/measure.exs
alias Koba.Work.{Capacity, Sampler}

Application.put_env(:koba, :workspace, File.cwd!())

Enum.reduce(1..3, {nil, []}, fn number, {previous, history} ->
  if number > 1, do: Process.sleep(5_000)
  {duration, reading} = :timer.tc(&Sampler.measure/0, :millisecond)
  history = Capacity.profile(history, reading, System.monotonic_time(:millisecond))

  sample =
    reading
    |> Capacity.observe(previous)
    |> Map.put(:duration_ms, duration)
    |> Map.put(:load_limit, Capacity.load_limit(history, reading.cores))

  decision = Capacity.summary(sample, {nil, nil}, [], [])

  IO.inspect(
    Map.take(decision, [:cores, :processor, :load, :memory, :disk, :duration_ms, :target, :cause]),
    label: "Reading #{number}"
  )

  {sample, history}
end)
