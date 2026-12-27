defmodule KobaWeb.ComputerSocket do
  @moduledoc """
  The connection of a connector. The `auth_token` of Phoenix has its key, or the code that adds it.
  See `docs/specs/k34-many-computers.md`. `KobaWeb.ComputerAccess` checks the request first.

  The socket keeps only the identifier of the computer or the hash of the code. So no error of its
  process can show a secret.
  """
  use Phoenix.Socket, log: false, max_channels_per_transport: 1

  alias Koba.Computers
  alias Koba.Computers.Message

  defoverridable handle_in: 2

  channel "computer", KobaWeb.ComputerChannel

  @impl true
  def connect(_parameters, socket, %{auth_token: "" <> secret}) do
    code = Computers.hash(secret)

    cond do
      id = Computers.by_key(secret) -> {:ok, assign(socket, :computer, id)}
      Computers.code?(code, DateTime.utc_now()) -> {:ok, assign(socket, :code, code)}
      true -> {:error, :unknown}
    end
  end

  def connect(_parameters, _socket, _info), do: {:error, :unknown}

  @impl true
  def id(%{assigns: %{computer: id}}), do: Computers.topic(id)
  def id(_socket), do: nil

  @doc "Only this status tells a connector that it cannot connect again."
  def handle_error(conn, :unknown), do: Plug.Conn.send_resp(conn, 401, "")

  # A message can come in parts, and Phoenix has a limit only for each part. A text that is not a
  # message of Phoenix closes the connection without a text in the log.
  @impl true
  def handle_in({text, _options} = message, state) do
    if IO.iodata_length(text) > Message.longest_from_computer() or not message?(text),
      do: {:stop, {:shutdown, :wrong_message}, state},
      else: super(message, state)
  end

  defp message?(text) do
    case Jason.decode(text) do
      {:ok, [join, ref, "" <> _topic, "" <> _name, %{}]} -> ref?(join) and ref?(ref)
      _ -> false
    end
  end

  defp ref?(ref), do: ref == nil or (is_binary(ref) and byte_size(ref) <= 20)
end
