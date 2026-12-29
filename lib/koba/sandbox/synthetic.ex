defmodule Koba.Sandbox.Synthetic do
  @moduledoc "One local process per synthetic trial. No guest, credentials, ports or files."
  @behaviour Koba.Sandbox.Provider

  alias Koba.Sandbox.Provider

  @impl true
  def run(trial) do
    idle = info(:memory)
    before = info(:reductions)
    {cold, values} = :timer.tc(fn -> Enum.to_list(1..trial.conditions.seed) end)
    {first, initial} = :timer.tc(fn -> sum(trial.candidate.patch, values) end)
    {warm, answer} = :timer.tc(fn -> sum(trial.candidate.patch, values) end)

    {test, passed} =
      :timer.tc(fn ->
        initial == answer and answer == div(length(values) * (length(values) + 1), 2)
      end)

    memory = info(:memory)

    measurements =
      Map.merge(Provider.measurements(), %{
        cold_us: cold,
        first_us: first,
        warm_us: warm,
        test_us: test,
        idle_bytes: idle,
        observed_bytes: max(idle, memory),
        reductions: info(:reductions) - before
      })

    status =
      cond do
        max(idle, memory) > trial.conditions.memory_bytes -> :limit
        passed -> :passed
        true -> :failed
      end

    %{
      status: status,
      measurements: measurements,
      conditions: trial.conditions,
      checks: [%{name: "Sum the fixture", passed: passed}],
      artifacts: [
        %{revision: trial.conditions.revision, patch: trial.candidate.patch, result: answer}
      ]
    }
  end

  defp info(key), do: Process.info(self(), key) |> elem(1)
  defp sum("original", values), do: Enum.sum(values)
  defp sum("candidate", values), do: Enum.reduce(values, 0, &+/2)
  defp sum(_, _), do: nil
end
