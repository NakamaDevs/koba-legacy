defmodule KobaWeb.Guard do
  @moduledoc """
  The check of each request to a server, before all sockets, plugs, and routes. So a new address is closed
  until it is in this module. See decisions 6 to 10 of `docs/specs/k36-sign-in-to-the-server.md`.

  Only the session of the owner gives a right. Without the server mode, this module changes nothing.
  """
  import Plug.Conn

  alias Koba.{ServerMode, SignIn}
  alias KobaWeb.ReturnPath

  # Programs ask these addresses, so they get no page. Other sites can also ask them, with the cookie of the
  # owner, so they need the own `Origin`.
  @programs ~w(live api hooks)

  @account_sign_in [
    {"POST", ["passkey", "start"]},
    {"POST", ["passkey"]},
    {"POST", ["github"]},
    {"GET", ["github", "callback"]},
    {"GET", ["invite"]},
    {"POST", ["invite"]},
    {"GET", ["recovery"]},
    {"POST", ["recovery"]},
    {"GET", ["access"]},
    {"POST", ["access"]}
  ]

  @doc "Calls the function when the request can go on."
  def call(conn, function) do
    if settings = ServerMode.settings(),
      do: check(conn, settings, function),
      else: function.(conn)
  end

  @doc "The session that this module found for the request, or nil."
  def session(conn), do: conn.private[:koba_session]

  defp check(%{method: "GET", path_info: ["health"]} = conn, _settings, _function),
    do: conn |> put_resp_content_type("text/plain") |> send_resp(200, "ok") |> halt()

  defp check(conn, settings, function) do
    cond do
      String.downcase(conn.host) != settings.host -> refuse(conn, 403)
      # `KobaWeb.ComputerAccess` has the rules of the connectors.
      match?(["computer" | _], conn.path_info) -> function.(conn)
      not origin?(conn) -> refuse(conn, 403)
      static?(conn) -> function.(conn)
      sign_in?(conn) -> conn |> put_private(:koba_session, find(conn, settings)) |> function.()
      session = find(conn, settings) -> own(conn, session, function)
      conn.method == "GET" and page?(conn) -> to_sign_in(conn)
      true -> refuse(conn, 401)
    end
  end

  defp own(conn, session, function) do
    cond do
      get_req_header(conn, "origin") == [] and needs_origin?(conn) ->
        refuse(conn, 403)

      # A guest can only read, also with a request that no page offers (#57).
      not KobaWeb.GuestAccess.permits?(conn, session) ->
        if conn.method == "GET" and page?(conn),
          do: conn |> put_resp_header("location", "/guest") |> refuse(302),
          else: refuse(conn, 403)

      true ->
        conn
        |> put_private(:koba_session, session)
        |> register_before_send(&put_resp_header(&1, "cache-control", "no-store"))
        |> function.()
    end
  end

  # These are open also without a session. With one, `KobaWeb.Access` must keep it for the other open pages.
  defp sign_in?(%{path_info: ["sign-in"]} = conn), do: conn.method in ~w(GET POST)
  defp sign_in?(%{path_info: ["sign-in", "callback"]} = conn), do: conn.method == "GET"

  # The passkey, GitHub, an invite, a recovery code, and the request for access (#57). Only the addresses of
  # the router are open, so each other address below "sign-in" has the answer of an address that is not there.
  defp sign_in?(%{path_info: ["sign-in" | rest]} = conn),
    do: {conn.method, rest} in @account_sign_in

  defp sign_in?(_conn), do: false

  defp static?(%{path_info: [first | _]} = conn),
    do: conn.method in ~w(GET HEAD) and first in KobaWeb.static_paths()

  defp static?(_conn), do: false

  # A form of another site has its `Origin`. A form of Koba without one still has the CSRF token.
  defp origin?(conn) do
    (program?(conn) == false and conn.method in ~w(GET HEAD)) or
      Enum.all?(get_req_header(conn, "origin"), &(&1 == ServerMode.origin()))
  end

  defp needs_origin?(%{path_info: ["live" | _]}), do: true
  defp needs_origin?(%{path_info: ["mado", "socket" | _]}), do: true
  defp needs_origin?(conn), do: program?(conn) and conn.method != "GET"

  # The socket of the interface Mado is a program as `live` is. See `docs/specs/k102-mado-a2ui.md`.
  defp program?(%{path_info: ["mado", "socket" | _]}), do: true
  defp program?(conn), do: List.first(conn.path_info) in @programs
  defp page?(conn), do: not program?(conn) and List.first(conn.path_info) != "phoenix"

  defp find(conn, settings) do
    id = fetch_cookies(conn).cookies[SignIn.cookie()]
    SignIn.find(settings, id, DateTime.utc_now())
  end

  defp to_sign_in(conn) do
    query = if conn.query_string == "", do: "", else: "?" <> conn.query_string
    path = conn.request_path <> query
    way = if ReturnPath.good?(path), do: "?" <> URI.encode_query(to: path), else: ""

    conn
    |> put_resp_header("location", "/sign-in" <> way)
    |> refuse(302)
  end

  # Without a text, so it does not say if the address is there.
  defp refuse(conn, status) do
    conn |> put_resp_header("cache-control", "no-store") |> send_resp(status, "") |> halt()
  end
end
