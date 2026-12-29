defmodule Koba.Demo.Watcher do
  @moduledoc """
  The step after a release (#41): when Koba read a new release, this process starts its demo video. It needs
  no person. See `Koba.Demo.after_releases/0`.
  """
  use GenServer

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    Koba.ReleaseHistory.subscribe()
    {:ok, nil}
  end

  @impl true
  def handle_info(:releases_read, state) do
    # In an outage of the database, the next read of the releases tries again.
    if not Koba.ServerMode.on?(), do: Koba.Database.attempt(&Koba.Demo.after_releases/0)
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}
end
