defmodule Koba.Computers.Connections do
  @moduledoc """
  Knows which computers are connected now. A new connection of a computer replaces the older one here,
  one after the other, so two connections cannot end each other. See decisions 16 and 17 of
  `docs/specs/k34-many-computers.md`.
  """
  use GenServer

  require Logger

  alias Koba.Computers

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The calling process is now the connection of this computer. The older one gets `:replaced`."
  def enter(id), do: GenServer.call(__MODULE__, {:enter, id})

  @doc "The identifiers of the connected computers."
  def list, do: GenServer.call(__MODULE__, :list)

  @doc "Sends `{:ask, name, fields}` to the connection of a computer."
  def ask(id, name, fields), do: GenServer.call(__MODULE__, {:ask, id, {:ask, name, fields}})

  @impl true
  def init(nil) do
    # A normal stop of Koba also saves the time.
    Process.flag(:trap_exit, true)
    {:ok, %{}}
  end

  @impl true
  def handle_call({:enter, id}, {connection, _tag}, connections) do
    with {older, monitor} <- connections[id] do
      Process.demonitor(monitor, [:flush])
      send(older, :replaced)
    end

    changed(id)
    {:reply, :ok, Map.put(connections, id, {connection, Process.monitor(connection)})}
  end

  def handle_call(:list, _from, connections), do: {:reply, Map.keys(connections), connections}

  def handle_call({:ask, id, message}, _from, connections) do
    case connections[id] do
      {connection, _monitor} ->
        send(connection, message)
        {:reply, :ok, connections}

      nil ->
        {:reply, {:error, :not_connected}, connections}
    end
  end

  @impl true
  def handle_info({:DOWN, monitor, :process, _pid, _reason}, connections) do
    {gone, others} = Map.split_with(connections, fn {_id, {_, known}} -> known == monitor end)

    for {id, _} <- gone do
      changed(id)
      Process.send_after(self(), {:gone, id}, Application.get_env(:koba, :computer_gone, 60_000))
    end

    {:noreply, others}
  end

  # A computer that came back in this time gives no notification. See K49.
  def handle_info({:gone, id}, connections) do
    if not is_map_key(connections, id), do: saved(fn -> Koba.Notices.computer_gone(id) end)
    {:noreply, connections}
  end

  def handle_info({:EXIT, _pid, _reason}, connections), do: {:noreply, connections}

  @impl true
  def terminate(_reason, connections), do: for({id, _} <- connections, do: changed(id))

  # Without the database, the connections stay as they are, and only this time is missing.
  defp changed(id) do
    saved(fn ->
      Computers.seen(id, DateTime.utc_now())
      Computers.broadcast(:computers_changed)
    end)
  end

  defp saved(function) do
    function.()
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      Logger.warning("Koba could not save the time of a connection: #{inspect(error.__struct__)}")
  end
end
