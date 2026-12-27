defmodule Koba.Connector.Client do
  @moduledoc """
  One connection to the server. It gives each message to the process that started it, as
  `{:frame, client, text}`, and says `{:closed, client}` at its end.

  `websockex` puts the header with the key in some errors. So no error of it goes to a text or a log, and
  this process always ends as normal.
  """
  use WebSockex

  @doc """
  Connects with a key or a code. An error is `:unknown` when the server does not know it, or a text for
  the owner. `cacerts` is only for a test. No option stops the check of the certificate.
  """
  def start_link(server, secret, cacerts \\ nil) do
    scheme = if server.scheme == "https", do: "wss", else: "ws"
    address = %{server | scheme: scheme, path: "/computer/websocket", query: "vsn=2.0.0"}
    token = "base64url.bearer.phx." <> Base.encode64(secret, padding: false)
    options = [extra_headers: [{"Sec-WebSocket-Protocol", "phoenix, " <> token}]]
    options = if cacerts, do: [cacerts: cacerts] ++ options, else: options

    # A file of this computer can give this name another address.
    options =
      if server.scheme == "http" and server.host == "localhost",
        do: [connect_host: "127.0.0.1"] ++ options,
        else: options

    with %WebSockex.Conn{} = conn <- WebSockex.Conn.new(address, options),
         {:ok, client} <- WebSockex.start_link(conn, __MODULE__, self()) do
      {:ok, client}
    else
      {:error, error} -> {:error, reason(error)}
      _ -> {:error, "The connection to the server failed."}
    end
  end

  def send_text(client, text), do: WebSockex.cast(client, {:send, text})

  @doc "Ends the connection now, also when the network does not answer."
  def stop(client) do
    Process.unlink(client)
    Process.exit(client, :kill)
  end

  defp reason(%WebSockex.RequestError{code: 401}), do: :unknown

  defp reason(%WebSockex.RequestError{code: code}),
    do: "The server refused the connection with the status #{code}."

  defp reason(%WebSockex.ConnError{original: {:tls_alert, _}}),
    do: "The certificate of the server is not correct, so nothing was sent."

  # These two are not errors of POSIX, so `:inet` has no text for them.
  defp reason(%WebSockex.ConnError{original: :timeout}), do: "The server does not answer."

  defp reason(%WebSockex.ConnError{original: :closed}),
    do: "The server closed the connection without an answer."

  defp reason(%WebSockex.ConnError{original: reason}) when is_atom(reason),
    do: "The server does not answer: #{:inet.format_error(reason)}."

  defp reason(_error), do: "The connection to the server failed."

  @impl true
  def handle_frame({:text, text}, owner) do
    send(owner, {:frame, self(), text})
    {:ok, owner}
  end

  def handle_frame(_other, owner) do
    send(owner, {:frame, self(), nil})
    {:ok, owner}
  end

  @impl true
  def handle_cast({:send, text}, owner), do: {:reply, {:text, text}, owner}

  @impl true
  def handle_info(_message, owner), do: {:ok, owner}

  @impl true
  def terminate(_reason, owner) do
    send(owner, {:closed, self()})
    exit(:normal)
  end
end
