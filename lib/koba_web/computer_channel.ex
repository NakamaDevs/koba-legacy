defmodule KobaWeb.ComputerChannel do
  @moduledoc """
  The messages of one connector. `Koba.Computers.Message` checks each one, and the server saves nothing
  from a wrong one. See `docs/specs/k34-many-computers.md`.
  """
  use Phoenix.Channel, log_join: false, log_handle_in: false

  alias Koba.Computers
  alias Koba.Computers.{Connections, Message}

  # The socket subscribed to its "disconnect" before this look, and "Remove" deletes the row before it
  # sends that. So no removal is between them.
  @impl true
  def join("computer", _fields, %{assigns: %{computer: id}} = socket) do
    if Computers.get(id) do
      :ok = Connections.enter(id)
      {:ok, socket}
    else
      disconnect(socket)
      {:error, %{reason: "unknown_computer"}}
    end
  end

  def join("computer", _fields, socket), do: {:ok, socket}

  @impl true
  def handle_in(name, fields, socket) do
    case Message.from_computer(name, fields) do
      {:ok, message} -> save(message, socket)
      {:error, reason} -> refuse(reason, socket)
    end
  end

  # A connection with a code can only add a computer.
  defp save({:add, key_hash}, %{assigns: %{code: code}} = socket) do
    case Computers.add(code, key_hash, DateTime.utc_now()) do
      {:ok, _id} -> {:reply, :ok, socket}
      {:error, :refused} -> refuse("refused", socket)
    end
  end

  defp save({:state, _id, state}, %{assigns: %{computer: computer}} = socket),
    do: saved(Computers.save_state(computer, state, DateTime.utc_now()), socket)

  defp save({:folder, _id, clone}, %{assigns: %{computer: computer}} = socket),
    do: saved(Computers.save_folder(computer, clone, DateTime.utc_now()), socket)

  defp save({:refused, _id, reason}, %{assigns: %{computer: computer}} = socket) do
    Computers.broadcast({:computer_refused, computer, reason})
    {:reply, :ok, socket}
  end

  defp save(_message, socket), do: refuse("wrong_message", socket)

  defp saved(:ok, socket), do: {:reply, :ok, socket}

  defp saved(:refused, socket), do: refuse("wrong_message", socket)

  defp saved(:gone, socket) do
    disconnect(socket)
    {:stop, {:shutdown, :gone}, socket}
  end

  defp refuse(reason, socket), do: {:reply, {:error, %{reason: reason}}, socket}

  @impl true
  def handle_info({:ask, name, fields}, socket) do
    push(socket, name, fields)
    {:noreply, socket}
  end

  def handle_info(:replaced, socket) do
    push(socket, "replaced", %{})
    disconnect(socket)
    {:stop, {:shutdown, :replaced}, socket}
  end

  # The message comes after each push of this process, so the connector gets them first.
  defp disconnect(socket) do
    message = %Phoenix.Socket.Broadcast{topic: socket.id, event: "disconnect", payload: %{}}
    send(socket.transport_pid, message)
  end
end
