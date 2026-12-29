defmodule Koba.Notices.Keeper do
  @moduledoc """
  Compares the notifications with the runs after each change, and gives Discord what waits. The work is
  in other processes, because a delivery can take a minute and an error must not stop this one.
  """
  use GenServer

  alias Koba.{Notices, Tasks, Work}
  alias Koba.Notices.Discord

  # A retry and the minute before a message need a look without a change.
  @interval :timer.seconds(20)

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @impl true
  def init(options) do
    Notices.subscribe()
    Work.subscribe()
    Tasks.subscribe()
    send(self(), :tick)
    {:ok, %{pause: Keyword.get(options, :pause, 500), soon?: false, busy: %{}}}
  end

  @impl true
  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, @interval)
    {:noreply, soon(state)}
  end

  def handle_info(:look, state) do
    state = %{state | soon?: false}

    {:noreply,
     state
     |> start(:settle, &Notices.settle/0)
     |> start(:discord, fn -> Discord.work(DateTime.utc_now(:second)) end)
     # The answers of the owner in a thread (#104, part 2).
     |> start(:replies, fn -> Koba.Notices.Replies.work(DateTime.utc_now(:second)) end)}
  end

  def handle_info({ref, _result}, state) when is_reference(ref), do: {:noreply, state}

  def handle_info({:DOWN, ref, :process, _, _}, state) do
    {{_ref, again?}, busy} = pop(state.busy, ref)
    state = %{state | busy: busy}
    {:noreply, if(again?, do: soon(state), else: state)}
  end

  # A change of the runs, the tasks, or the notifications.
  def handle_info(_change, state), do: {:noreply, soon(state)}

  # An agent can cause many changes each second.
  defp soon(%{soon?: true} = state), do: state

  defp soon(state) do
    Process.send_after(self(), :look, state.pause)
    %{state | soon?: true}
  end

  # Only one of each kind. A change in the meantime gives one more look after it.
  defp start(state, name, work) do
    entry =
      case state.busy[name] do
        nil -> {Task.Supervisor.async_nolink(Koba.Work.Programs, work).ref, false}
        {ref, _again?} -> {ref, true}
      end

    put_in(state.busy[name], entry)
  end

  defp pop(busy, ref) do
    {name, entry} = Enum.find(busy, {nil, {ref, false}}, fn {_, {known, _}} -> known == ref end)
    {entry, Map.delete(busy, name)}
  end
end
