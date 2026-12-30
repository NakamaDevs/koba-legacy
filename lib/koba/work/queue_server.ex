defmodule Koba.Work.QueueServer do
  @moduledoc "Starts the tickets of `Koba.Work.Queue`, after each change of the work and each 15 seconds."
  use GenServer

  alias Koba.{Database, Work}
  alias Koba.Work.Queue

  @tick :timer.seconds(15)
  # Many changes come at the same time, and one look is enough for them.
  @pause 300

  def start_link(options),
    do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @impl true
  def init(_options) do
    Work.subscribe()
    {:ok, later(nil, 0)}
  end

  @impl true
  def handle_info(:look, timer) do
    # In an outage of the database, the next look tries again.
    Database.attempt(&Queue.look/0)

    # A machine without work sleeps by itself (#118). Without an idle machine, these are two small reads.
    Database.attempt(&Koba.Sandbox.Machines.sleep_idle/0)
    {:noreply, later(timer, @tick)}
  end

  def handle_info(:work_changed, timer) do
    left = Process.read_timer(timer)
    {:noreply, if(left && left > @pause, do: later(timer, @pause), else: timer)}
  end

  defp later(timer, wait) do
    if timer, do: Process.cancel_timer(timer)
    Process.send_after(self(), :look, wait)
  end
end
