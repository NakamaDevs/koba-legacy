defmodule KobaWeb.Access do
  @moduledoc """
  Says if a visitor can start an agent. Koba has no sign-in, so it asks how the request came:
  directly on this computer, or through `tailscale serve`, which names the person. Another
  device of the tailnet has no name of a person. See `docs/specs/k17-agents.md`.

  It also keeps the origin of the request for `KobaWeb.TranscriptAccess`, with stricter rules:
  `local`, `person`, or `other`.
  """
  import Plug.Conn

  def init(options), do: options

  @doc "Development tools give access to the host. A proxy must never forward a request to them."
  def dev_tools?(conn, :dev, true, false),
    # A proxy that follows the standard adds `Via`, also when it adds no other header (#138).
    do: local?(conn) and get_req_header(conn, "via") == []

  def dev_tools?(_conn, _build, _enabled, _server), do: false

  def call(conn, _options) do
    if Koba.ServerMode.on?(), do: server(conn), else: here(conn)
  end

  defp here(conn) do
    conn
    |> put_session(:may_act, may_act?(conn))
    |> put_session(:origin, origin(conn))
  end

  # Nobody can start an agent there. Each live page needs the hash of the session that `KobaWeb.Guard`
  # found. See `docs/specs/k36-sign-in-to-the-server.md`.
  defp server(conn) do
    conn = conn |> put_session(:may_act, false) |> put_session(:origin, "server")

    if session = KobaWeb.Guard.session(conn) do
      conn
      |> put_session(:sign_in, session.id_hash)
      |> put_session(:live_socket_id, Koba.SignIn.topic(session.id_hash))
    else
      conn |> delete_session(:sign_in) |> delete_session(:live_socket_id)
    end
  end

  @doc "If the request came directly from this computer. `KobaWeb.Api` also asks this."
  def local?(conn) do
    loopback?(conn) and conn.host in ["127.0.0.1", "localhost", "::1", "[::1]"] and
      not Enum.any?(conn.req_headers, fn {name, _value} -> proxy?(name) end)
  end

  defp loopback?(conn), do: conn.remote_ip in [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]

  defp origin(conn) do
    person = conn |> get_req_header("tailscale-user-login") |> List.first("")

    cond do
      not loopback?(conn) -> "other"
      local?(conn) -> "local"
      # Tailscale removes these headers from a request before it adds its own.
      person != "" and may_act?(conn) and forwarded?(conn) -> "person"
      true -> "other"
    end
  end

  defp proxy?(name),
    do:
      name in ["forwarded", "x-real-ip"] or
        String.starts_with?(name, ["x-forwarded-", "tailscale-"])

  defp forwarded?(conn), do: get_req_header(conn, "x-forwarded-for") != []

  defp may_act?(conn) do
    person = conn |> get_req_header("tailscale-user-login") |> List.first("")

    cond do
      # A foreign name for this address could be the page of another person.
      forwarded?(conn) -> person != "" and String.ends_with?(conn.host, ".ts.net")
      true -> conn.host in ["127.0.0.1", "localhost", "::1"]
    end
  end
end
