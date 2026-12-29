defmodule Koba.Inbox.Poller do
  @moduledoc "Reads each source of the inbox that is on, each 10 minutes. Without a source, it does nothing. See #143."
  use GenServer

  @interval :timer.minutes(10)

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    Process.send_after(self(), :read, :timer.seconds(30))
    {:ok, nil}
  end

  @impl true
  def handle_info(:read, state) do
    Process.send_after(self(), :read, @interval)
    # Another process reads, so a slow source does not stop this one.
    Task.Supervisor.start_child(Koba.Work.Programs, &Koba.Inbox.Desk.read_all/0)
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}
end
