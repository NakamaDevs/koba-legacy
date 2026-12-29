defmodule Koba.Outbox.Sender do
  @moduledoc """
  Sends the entries of `Koba.Outbox.Queue` whose time came, one pass each minute, and also at once when
  somebody asks. It also looks for work on a ticket that has no run. One process sends, so two passes never
  send the same entry.
  """
  use GenServer

  require Logger

  alias Koba.Outbox.Queue

  @pause :timer.seconds(60)
  # The look for work without a run reads Git, so it comes less often.
  @detect 10

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Asks for a pass now. Without the process, for example in a test, it does nothing."
  def kick, do: if(pid = GenServer.whereis(__MODULE__), do: send(pid, :kick))

  @impl true
  def init(nil) do
    Process.send_after(self(), :pass, @pause)
    {:ok, %{passes: 0}}
  end

  @impl true
  def handle_info(:pass, state) do
    state = pass(state)
    Process.send_after(self(), :pass, @pause)
    {:noreply, state}
  end

  def handle_info(:kick, state), do: {:noreply, pass(%{state | passes: state.passes - 1})}
  def handle_info(_other, state), do: {:noreply, state}

  defp pass(state) do
    safely(fn -> Queue.drain() end)
    if rem(state.passes, @detect) == 0, do: safely(fn -> Koba.TrackerWrites.detect() end)
    %{state | passes: state.passes + 1}
  end

  defp safely(step) do
    step.()
  rescue
    error -> Logger.warning("the outbox did not finish a pass: #{Exception.message(error)}")
  catch
    :exit, reason -> Logger.warning("the outbox did not finish a pass: #{inspect(reason)}")
  end
end
