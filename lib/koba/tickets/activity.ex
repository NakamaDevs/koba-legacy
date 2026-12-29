defmodule Koba.Tickets.Activity do
  @moduledoc """
  What the ticket agents did since the start of Koba, only in memory: the failed saves, and the numbers of the
  turns and of the saves. It runs only on your computer. See `docs/specs/k45-see-what-jido-does.md`.

  An error can have the text of a ticket or a value of the database. So this process never gets an error, only
  its type and its code, and these are fixed names of Jido.
  """
  use GenServer

  @topic "jido"
  @limit 100
  @turn [:jido, :agent_server, :turn]
  @save [:jido, :persistence, :operation]
  @numbers %{count: 0, failures: 0, sum: 0, longest: 0}

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)

  @doc """
  The newest failures first, and the numbers with times in milliseconds. Without this process, all is empty.
  """
  def read do
    if pid = GenServer.whereis(__MODULE__), do: GenServer.call(pid, :read), else: page(new())
  end

  @doc """
  Adds one failed save. The map has `repository`, `number`, `kind`, `type`, and `code`, and also `turn_id` or
  `signal_id` if there is one. This cannot stop a save: without this process, it does nothing.
  """
  def failed(failure), do: GenServer.cast(__MODULE__, {:failed, DateTime.utc_now(), failure})

  @doc "The name of the agent of a ticket."
  def agent(repository, number), do: "#{repository}##{number}"

  @doc "The sentence for the kind of a failure."
  def reason(:not_started), do: "Koba could not start the agent of this ticket."
  def reason(:refused), do: "Jido refused the data of the ticket."
  def reason(:database), do: "The database did not accept the save."

  def reason(:no_answer),
    do: "The agent did not answer in #{Koba.Tickets.Store.wait_seconds()} seconds."

  def reason(:late), do: "The agent did not answer in time."
  def reason(:other), do: "The turn failed for another reason. The log has the error."

  @doc "The events of `Jido.Telemetry.metrics/0` that this process counts, and the start of a turn."
  def events do
    counted =
      for %{event_name: event} <- Jido.Telemetry.metrics(),
          event == @turn ++ [:stop] or List.starts_with?(event, @save),
          uniq: true,
          do: event

    [@turn ++ [:start] | counted]
  end

  @impl true
  def init(nil) do
    # So that `terminate` runs at the end of Koba.
    Process.flag(:trap_exit, true)
    :telemetry.detach(__MODULE__)
    :ok = :telemetry.attach_many(__MODULE__, events(), &__MODULE__.observe/4, self())
    {:ok, new()}
  end

  @impl true
  def terminate(_reason, _state), do: :telemetry.detach(__MODULE__)

  @doc false
  # The agent runs this. An error here would remove the handler, so it only sends a message.
  def observe(event, measurements, metadata, receiver) do
    names = [:agent_id, :signal_id, :turn_id, :operation, :persistence_reason, :status]

    send(
      receiver,
      {:event, event, Map.get(measurements, :duration, 0), Map.take(metadata, names)}
    )

    :ok
  end

  @impl true
  def handle_call(:read, _from, state), do: {:reply, page(state), state}

  @impl true
  def handle_cast({:failed, at, failure}, state) do
    agent = agent(failure.repository, failure.number)
    signal = failure[:signal_id]
    {open, rest} = Map.pop(state.open, signal)
    turn = failure[:turn_id] || open

    # Jido gives the same stage for each failed turn, so only the save says that the database is the cause.
    kind =
      if failure.kind != :no_answer and MapSet.member?(state.unsaved, agent),
        do: :database,
        else: failure.kind

    failure = %{
      id: state.next,
      at: at,
      agent: agent,
      repository: failure.repository,
      number: failure.number,
      kind: kind,
      type: failure.type,
      code: failure.code,
      turn_id: turn,
      # Only until the turn starts.
      signal_id: if(turn, do: nil, else: signal)
    }

    state = %{
      state
      | next: state.next + 1,
        failures: Enum.take([failure | state.failures], @limit),
        unsaved: MapSet.delete(state.unsaved, agent),
        open: rest
    }

    {:noreply, changed(state)}
  end

  @impl true
  def handle_info({:event, @turn ++ [:start], _duration, turn}, state) do
    %{signal_id: signal, turn_id: id} = turn

    # A turn can start after the caller stopped the wait.
    failures =
      for failure <- state.failures do
        if failure.signal_id == signal,
          do: %{failure | turn_id: id, signal_id: nil},
          else: failure
      end

    if failures == state.failures,
      do: {:noreply, put_in(state.open[signal], id)},
      else: {:noreply, changed(%{state | failures: failures})}
  end

  def handle_info({:event, @turn ++ [:stop], duration, turn}, state) do
    good? = turn[:status] == :ok

    # A failed turn stays until its failure comes, because the answer of Jido does not always have the turn.
    state = if good?, do: update_in(state.open, &Map.delete(&1, turn[:signal_id])), else: state
    {:noreply, state |> count(:turns, duration, good?) |> changed()}
  end

  def handle_info({:event, @save ++ [_], duration, %{operation: :compare_and_swap} = save}, state) do
    agent = save[:agent_id]

    state =
      cond do
        # Koba creates the agent before each save. This answer says that it is there.
        save[:status] == :conflict and save[:persistence_reason] == nil ->
          %{state | already: state.already + 1, unsaved: MapSet.delete(state.unsaved, agent)}

        save[:status] == :ok ->
          %{count(state, :saves, duration, true) | unsaved: MapSet.delete(state.unsaved, agent)}

        true ->
          %{count(state, :saves, duration, false) | unsaved: MapSet.put(state.unsaved, agent)}
      end

    {:noreply, changed(state)}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp new do
    %{
      next: 1,
      failures: [],
      turns: @numbers,
      saves: @numbers,
      already: 0,
      # The turns that did not end well until now: the signal and the turn.
      open: %{},
      # The agents whose last save failed.
      unsaved: MapSet.new()
    }
  end

  defp count(state, group, duration, good?) do
    Map.update!(state, group, fn numbers ->
      %{
        count: numbers.count + 1,
        failures: numbers.failures + if(good?, do: 0, else: 1),
        sum: numbers.sum + duration,
        longest: max(numbers.longest, duration)
      }
    end)
  end

  defp page(state) do
    %{
      failures: state.failures,
      turns: times(state.turns),
      saves: times(state.saves),
      already: state.already
    }
  end

  defp times(numbers) do
    %{
      count: numbers.count,
      failures: numbers.failures,
      average: milliseconds(numbers.sum / max(numbers.count, 1)),
      longest: milliseconds(numbers.longest)
    }
  end

  defp milliseconds(native),
    do: native * 1000 / System.convert_time_unit(1, :second, :native)

  defp changed(state) do
    Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :jido_changed)
    state
  end
end
