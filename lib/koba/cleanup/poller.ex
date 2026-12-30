defmodule Koba.Cleanup.Poller do
  @moduledoc "Reads the leftovers after the first read of the workspace and then every 30 minutes."
  use GenServer
  require Logger

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    Koba.Workspace.subscribe()
    {:ok, :waits}
  end

  @impl true
  def handle_info(:workspace_observed, :waits), do: read()
  def handle_info(:workspace_observed, state), do: {:noreply, state}
  def handle_info(:read, _state), do: read()

  def handle_info(:run_now, state) do
    observe("manual")
    {:noreply, state}
  end

  defp observe(trigger) do
    record(trigger, [
      {"leftovers",
       fn ->
         with {:error, reason} <- Koba.Cleanup.observe() do
           Logger.warning("read of the closed tickets failed: #{inspect(reason)}")
           {:error, reason}
         end
       end}
    ])
  end

  # `Koba.Tasks.read/2` decides if a regular read starts.
  defp record("schedule", steps), do: Koba.Tasks.read("read-leftovers", steps)
  defp record(trigger, steps), do: Koba.Tasks.record("read-leftovers", trigger, steps)

  defp read do
    observe("schedule")
    Process.send_after(self(), :read, Koba.Tasks.read_interval())
    {:noreply, :reads}
  end
end
