defmodule Koba.ReleaseHistory.Poller do
  @moduledoc "Reads the releases of the repositories a minute after the start, and then every 15 minutes."
  use GenServer

  alias Koba.ReleaseHistory

  @first :timer.minutes(1)
  @interval :timer.minutes(15)

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Reads now. The page gets a message at the end."
  def read do
    if pid = Process.whereis(__MODULE__), do: send(pid, :run_now)
    :ok
  end

  @impl true
  def init(nil) do
    Process.send_after(self(), :read, @first)
    {:ok, nil}
  end

  @impl true
  def handle_info(:read, state) do
    observe()
    Process.send_after(self(), :read, @interval)
    {:noreply, state}
  end

  def handle_info(:run_now, state) do
    observe()
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # In an outage of the database or of GitHub, the next read tries again.
  defp observe do
    Koba.Database.attempt(fn -> ReleaseHistory.observe() end)
    Koba.Database.attempt(fn -> Koba.Delivery.Quality.observe() end)
  end
end
