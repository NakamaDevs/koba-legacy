defmodule Koba.Alone do
  @moduledoc """
  Only one Koba uses a database. Two would start the same step or the same task. This process takes a lock of
  PostgreSQL before the first part of Koba that writes, and PostgreSQL ends the lock with its connection.

  A second Koba does not start. When the connection ends later, for example because the database is slow, this
  process takes the lock again, and Koba goes on. See decision 12 of `docs/specs/k51-fast-restart.md`.
  """
  use GenServer
  require Logger

  @lock 5_106_975_071
  # The connection of a Koba that stopped can stay for a moment.
  @wait :timer.seconds(10)
  @database :timer.seconds(10)
  @again :timer.seconds(5)
  @text "Another Koba uses this database, so this one does not start. Stop the other one first, or use " <>
          "another database."

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: options[:name])

  def child_spec(options) do
    options = if options == [], do: [name: __MODULE__], else: options
    %{id: __MODULE__, start: {__MODULE__, :start_link, [options]}}
  end

  @impl true
  def init(options) do
    query = options[:query] || (&Postgrex.query/3)

    config =
      Koba.Repo.config()
      |> Keyword.take(~w(hostname port username password database socket_options ssl)a)
      |> Keyword.merge(pool_size: 1, after_connect: {__MODULE__, :take, [self(), query]})

    {:ok, connection} = Postgrex.start_link(config)
    state = %{connection: connection, query: query, again: options[:again] || @again}
    first(state, options[:wait] || @wait)
  end

  # Without an answer, Koba cannot know if it is alone. It waits, because a slow database never ends Koba (K46).
  defp first(state, wait) do
    receive do
      {:lock, true} -> {:ok, state}
      {:lock, _} -> wait(state, wait, now() + wait)
    after
      @database ->
        say_slow()
        first(state, wait)
    end
  end

  # Only the answer that another Koba has the lock counts for the limit.
  defp wait(state, wait, limit) do
    case take(state.connection, state.query) do
      true ->
        {:ok, state}

      :error ->
        say_slow()
        Process.sleep(state.again)
        wait(state, wait, now() + wait)

      false ->
        if now() > limit do
          {:stop, {:shutdown, @text}}
        else
          Process.sleep(200)
          wait(state, wait, limit)
        end
    end
  end

  defp say_slow,
    do: Logger.warning("The database gives no answer. Koba starts when it answers.")

  @doc false
  def take(connection, pid, query), do: send(pid, {:lock, take(connection, query)})

  # An error says nothing about another Koba.
  defp take(connection, query) do
    case query.(connection, "SELECT pg_try_advisory_lock($1)", [@lock]) do
      {:ok, %{rows: [[got?]]}} -> got?
      {:error, _} -> :error
    end
  end

  # A new connection after the start.
  @impl true
  def handle_info({:lock, true}, state), do: {:noreply, state}

  def handle_info({:lock, _}, state) do
    Logger.warning("Koba lost its lock of the database, and tries to get it again.")
    Process.send_after(self(), :again, state.again)
    {:noreply, state}
  end

  def handle_info(:again, state) do
    if take(state.connection, state.query) != true,
      do: Process.send_after(self(), :again, state.again)

    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp now, do: System.monotonic_time(:millisecond)
end
