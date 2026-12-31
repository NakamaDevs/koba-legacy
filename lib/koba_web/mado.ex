defmodule KobaWeb.Mado do
  @moduledoc """
  The addresses of the interface Mado: `/mado/socket` is one WebSocket with A2UI messages, and `/mado` has
  the files of the client, so the client and Koba have the same origin. See `docs/specs/k102-mado-a2ui.md`
  and `docs/mado.md`.

  The socket has the guard of the live pages. On one computer, only a page that this Koba served on this
  computer connects: the request comes directly from this computer, and its `Origin` is the address of Koba.
  On a server, `KobaWeb.Guard` checked the session and the `Origin` before, and only the owner connects.
  There is no key, because a page cannot keep one.
  """
  import Plug.Conn

  alias Koba.ServerMode
  alias KobaWeb.{Access, Guard}

  @files Plug.Static.init(at: "/mado", from: {:koba, "priv/static/mado"}, gzip: false)
  # Milliseconds without a message. The socket sends a sign of life more often.
  @timeout 60_000

  def init(options), do: options

  def call(%{path_info: ["mado", "socket"]} = conn, _options) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    cond do
      conn.method != "GET" -> refuse(conn, 405)
      not permitted?(conn) -> refuse(conn, 403)
      true -> upgrade(conn)
    end
  end

  def call(%{path_info: ["mado" | rest], method: method} = conn, _options)
      when method in ~w(GET HEAD) do
    # The start page has no name in the address.
    conn =
      if rest == [],
        do: %{conn | path_info: ["mado", "index.html"], request_path: "/mado/index.html"},
        else: conn

    case Plug.Static.call(conn, @files) do
      %{halted: true} = conn -> conn
      conn -> refuse(conn, 404)
    end
  end

  def call(conn, _options), do: conn

  defp permitted?(conn) do
    if ServerMode.on?() do
      session = Guard.session(conn)
      session != nil and Koba.Accounts.role(session) == :owner
    else
      Access.local?(conn) and own_origin?(conn)
    end
  end

  # A browser always sends the `Origin` of the page with a WebSocket. Another site has another one.
  defp own_origin?(conn) do
    own = "#{conn.scheme}://#{conn |> get_req_header("host") |> List.first(conn.host)}"
    get_req_header(conn, "origin") == [own]
  end

  defp upgrade(conn) do
    session = Guard.session(conn)

    conn
    |> WebSockAdapter.upgrade(KobaWeb.MadoSocket, %{sign_in: session && session.id_hash},
      timeout: @timeout,
      max_frame_size: 100_000
    )
    |> halt()
  rescue
    # The request is not the start of a WebSocket.
    WebSockAdapter.UpgradeError -> refuse(conn, 400)
  end

  defp refuse(conn, status), do: conn |> send_resp(status, "") |> halt()
end
