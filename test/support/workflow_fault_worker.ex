defmodule Koba.WorkflowFaultWorker do
  @moduledoc "A synthetic worker with a receipt store that outlives the workflow coordinator."
  @behaviour Koba.Workflow.Worker
  use Agent

  def start_link(script) do
    Agent.start_link(
      fn -> %{script: script, calls: [], lookups: [], receipts: %{}, effects: %{}} end,
      name: __MODULE__
    )
  end

  @doc "Script the replies of a step. The last reply repeats."
  def script(id, replies), do: Agent.update(__MODULE__, &put_in(&1, [:script, id], replies))
  def state, do: Agent.get(__MODULE__, & &1)
  def calls(id), do: Enum.count(state().calls, &(&1 == id))

  @impl true
  def run(step, operation) do
    case next(step["id"], operation) do
      # The effect and its receipt exist, but the worker stops before its reply.
      :lost_after ->
        store(operation, :passed)
        Process.exit(self(), :kill)

      :lost_before ->
        Process.exit(self(), :kill)

      {:hold, _} = hold ->
        hold

      # Tell the test, then wait. The test stops the coordinator here.
      {:block, owner} ->
        store(operation, :passed)
        send(owner, {:blocked, step["id"]})
        receive do: (:continue -> :passed)

      reply ->
        store(operation, reply)
        reply
    end
  end

  @impl true
  def lookup(operation) do
    Agent.get_and_update(__MODULE__, fn state ->
      reply =
        cond do
          state.script[:lookup] == :unavailable -> :unavailable
          result = state.receipts[operation] -> {:ok, result}
          true -> :not_found
        end

      {reply, %{state | lookups: [operation | state.lookups]}}
    end)
  end

  defp next(id, _operation) do
    Agent.get_and_update(__MODULE__, fn state ->
      {reply, rest} =
        case Map.get(state.script, id, [:passed]) do
          [last] -> {last, [last]}
          [reply | rest] -> {reply, rest}
        end

      {reply, %{state | calls: [id | state.calls], script: Map.put(state.script, id, rest)}}
    end)
  end

  defp store(operation, result) do
    Agent.update(__MODULE__, fn state ->
      %{
        state
        | receipts: Map.put(state.receipts, operation, result),
          effects: Map.update(state.effects, operation, 1, &(&1 + 1))
      }
    end)
  end
end
