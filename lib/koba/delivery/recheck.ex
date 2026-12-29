defmodule Koba.Delivery.Recheck do
  @moduledoc """
  Looks at the destinations of the releases again, two minutes after the start and then every 10 minutes. It needs
  no person. See `Koba.Delivery.Destinations`.
  """
  use GenServer

  alias Koba.Delivery.Destinations

  @first :timer.minutes(2)
  @interval :timer.minutes(10)

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    Koba.ReleaseHistory.subscribe()
    Process.send_after(self(), :look, @first)
    {:ok, nil}
  end

  @impl true
  def handle_info(:look, state) do
    look()
    Process.send_after(self(), :look, @interval)
    {:noreply, state}
  end

  # A new release on GitHub can be the one that a destination waits for.
  def handle_info(:releases_read, state) do
    look()
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # In an outage of the database, the next look tries again.
  defp look, do: Koba.Database.attempt(&Destinations.record/0)
end
