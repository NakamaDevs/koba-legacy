defmodule KobaWeb.GuardTest do
  @moduledoc "The check before all sockets, plugs, and routes. See `docs/specs/k36-sign-in-to-the-server.md`."
  use KobaWeb.ConnCase, async: false

  import Koba.ApiFixture, only: [home!: 0, key!: 0, observe!: 1, issue: 1]
  import Koba.ServerFixture

  alias Koba.{Computers, SignIn}

  setup context do
    home!()
    start_supervised!(Koba.Jido)
    start_supervised!(Koba.Computers.Connections)
    settings = if context[:one_computer], do: nil, else: server!()
    observe!([issue(7)])
    %{settings: settings}
  end

  # Each address of the program: the routes, the sockets, and the plugs before the router.
  defp addresses do
    routes = for route <- KobaWeb.Router.__routes__(), do: {route.verb, route.path}

    sockets =
      for {path, _socket, options} <- KobaWeb.Endpoint.__sockets__(),
          {kind, _} <- Keyword.take(options, [:websocket, :longpoll]),
          options[kind],
          method <- [:get, :post],
          do: {method, "#{path}/#{kind}"}

    api =
      for path <- ~w(/api /api/status /api/tickets /api/tickets/example/repo/7 /api/questions),
          do: {:get, path}

    act =
      for path <-
            ~w(/api/tickets/example/repo/7/start /api/tickets/example/repo/7/stop /api/questions/1/answer) ++
              ["/api/mcp"],
          do: {:post, path}

    routes ++ sockets ++ api ++ act ++ [{:get, "/phoenix/live_reload/socket/websocket"}]
  end

  defp fill(path) do
    path
    |> String.replace(":owner", "example")
    |> String.replace(":name", "repo")
    |> String.replace(":number", "7")
    |> String.replace(~r/:\w+/, Ecto.UUID.generate())
  end

  defp send!(conn, method, path, headers \\ []) do
    conn = Enum.reduce(headers, conn, fn {n, v}, conn -> put_req_header(conn, n, v) end)
    dispatch(conn, KobaWeb.Endpoint, method, path, nil)
  end

  @open ["/sign-in", "/sign-in/callback", "/computer/websocket"]

  # The ways to sign in to an account (#57). Only these methods are open, and each other one is refused.
  @account_ways %{
    "/sign-in/passkey/start" => [:post],
    "/sign-in/passkey" => [:post],
    "/sign-in/github" => [:post],
    "/sign-in/github/callback" => [:get],
    "/sign-in/invite" => [:get, :post],
    "/sign-in/recovery" => [:get, :post],
    "/sign-in/access" => [:get, :post]
  }

  test "K36-AC1 without a session, no address gives data", %{conn: conn, settings: settings} do
    now = DateTime.utc_now()
    ended = SignIn.open(settings, DateTime.add(now, -86_400))
    %{id_hash: hash} = SignIn.find(settings, closed = session!(), now)
    SignIn.close(hash)
    assert length(addresses()) > 30

    for id <- [nil, "", "wrong", String.duplicate("a", 43), ended, closed, hash],
        {verb, path} <- addresses(),
        path not in @open,
        method <- Enum.uniq([verb, :get, :post, :put, :delete, :head, :options, :patch]),
        method not in Map.get(@account_ways, path, []) do
      about = "#{method} #{path} #{id}"
      own = [{"origin", origin()}, {"content-type", "application/json"}]
      conn = conn |> visitor(id) |> send!(method, fill(path), own)

      if method == :get and conn.status == 302 do
        assert ["/sign-in?to=" <> _] = get_resp_header(conn, "location"), about
        refute String.starts_with?(path, ["/api", "/live", "/hooks"]), about
      else
        assert conn.status == 401, "#{about}: #{conn.status}"
      end

      assert conn.resp_body == "", about
      assert conn.halted
    end
  end

  test "K36-AC1 an address that is not there has the same answer", %{conn: conn} do
    for path <- ["/nothing", "/sign-in/other", "/sign-ins/1", "/health/a", "/computers", "/.env"] do
      conn = conn |> visitor() |> send!(:get, path)
      assert redirected_to(conn) == "/sign-in?to=" <> URI.encode_www_form(path)
      assert conn.resp_body == ""
    end

    for path <- ["/api/nothing", "/hooks", "/live", "/phoenix/a"],
        do: assert((conn |> visitor() |> send!(:get, path)).status == 401)

    # An address that cannot be the way back.
    long = "/tickets?repos=" <> String.duplicate("a", 2_000)
    assert conn |> visitor() |> send!(:get, long) |> redirected_to() == "/sign-in"
  end

  test "K36-AC1 each live page has the check of the session first" do
    groups =
      for %{metadata: %{phoenix_live_view: {_, _, _, session}}} = route <-
            KobaWeb.Router.__routes__(),
          do: {route.path, session.extra.on_mount}

    assert length(groups) > 10

    for {path, hooks} <- groups,
        do: assert(%{id: {KobaWeb.SignedIn, :default}} = hd(hooks), path)
  end

  test "K36-AC1 a static file is open, and nothing below its name is a page", %{conn: conn} do
    assert (conn |> visitor() |> send!(:get, "/robots.txt")).status == 200
    assert (conn |> visitor() |> send!(:post, "/robots.txt")).status == 401

    assert_error_sent 400, fn -> conn |> visitor() |> send!(:get, "/assets/../tickets") end
  end

  test "K36-AC2 the health address gives only ok", %{conn: conn} do
    for host <- [host(), "10.0.0.1", "localhost", "other.example.test"],
        id <- [nil, session!()] do
      conn = conn |> visitor(id) |> Map.put(:host, host) |> send!(:get, "/health")
      assert {conn.status, conn.resp_body} == {200, "ok"}
      assert ["text/plain" <> _] = get_resp_header(conn, "content-type")
      refute Enum.any?(conn.resp_headers, fn {name, _} -> name in ["server", "set-cookie"] end)
    end

    assert (conn |> visitor() |> send!(:post, "/health")).status == 401
  end

  test "K36-AC13 an address, a header, or the key of the API gives no right", %{conn: conn} do
    {_home, key} = key!()

    trusted = [
      [],
      [{"x-forwarded-for", "127.0.0.1"}, {"x-forwarded-proto", "https"}],
      [{"x-real-ip", "127.0.0.1"}, {"forwarded", "for=127.0.0.1;host=localhost"}],
      [{"x-forwarded-for", "100.64.0.9"}, {"tailscale-user-login", "owner@example.test"}],
      [{"x-forwarded-user", "owner"}, {"remote-user", "owner"}],
      [{"authorization", "Bearer " <> key}]
    ]

    for headers <- trusted,
        address <- [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}, {192, 0, 2, 7}] do
      visitor = %{visitor(conn) | remote_ip: address}
      assert send!(visitor, :get, "/api/status", headers).status == 401
      assert visitor |> send!(:get, "/tickets", headers) |> redirected_to() =~ "/sign-in"
    end
  end

  test "K36-AC13 another Host name is refused, also with a session", %{conn: conn} do
    id = session!()
    assert (conn |> visitor(id) |> send!(:get, "/tickets")).status == 200
    upper = conn |> visitor(id) |> Map.put(:host, String.upcase(host()))
    assert send!(upper, :get, "/tickets").status == 200

    for host <- ["localhost", "127.0.0.1", "computer.example.ts.net", "a." <> host(), ""],
        path <- ["/tickets", "/sign-in", "/api/status", "/robots.txt", "/computer/websocket"] do
      conn = conn |> visitor(id) |> Map.put(:host, host) |> send!(:get, path)
      assert {conn.status, conn.resp_body} == {403, ""}, host <> path
    end
  end

  test "K36-AC15 the API and MCP work with the session", %{conn: conn} do
    owner = visitor(conn, session!())
    conn = send!(owner, :get, "/api/status")
    assert %{"version" => _} = json_response(conn, 200)
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    tickets = owner |> send!(:get, "/api/tickets") |> json_response(200)
    assert %{"tickets" => [%{"number" => 7}]} = tickets

    list = %{jsonrpc: "2.0", id: 1, method: "tools/list", params: %{}}

    ask = fn headers ->
      owner
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json, text/event-stream")
      |> then(&Enum.reduce(headers, &1, fn {n, v}, c -> put_req_header(c, n, v) end))
      |> post("/api/mcp", Jason.encode!(list))
    end

    conn = ask.([{"origin", origin()}])
    assert conn.status == 200

    for tool <- ~w(status tickets ticket questions start),
        do: assert(conn.resp_body =~ ~s("#{tool}"))

    for headers <- [[] | wrong_origins()] do
      conn = ask.(headers)
      assert {conn.status, conn.resp_body} == {403, ""}, inspect(headers)
    end

    for headers <- wrong_origins(),
        do: assert(send!(owner, :get, "/api/status", headers).status == 403)
  end

  defp wrong_origins do
    for origin <- [
          "https://other.example.test",
          "https://example.test",
          "http://" <> host(),
          origin() <> ":444",
          origin() <> ".example.test",
          "null",
          ""
        ],
        do: [{"origin", origin}]
  end

  test "K36-AC15 a hook, a live connection, and a form have the own Origin", %{conn: conn} do
    owner = visitor(conn, session!())
    hook = "/hooks/agents/" <> Ecto.UUID.generate()

    for {method, path} <- [
          {:post, hook},
          {:get, "/live/websocket?vsn=2.0.0"},
          {:get, "/live/longpoll?vsn=2.0.0"},
          {:post, "/live/longpoll?vsn=2.0.0"}
        ],
        headers <- [[] | wrong_origins()],
        do: assert(send!(owner, method, path, headers).status == 403, path)

    # A program of this computer sends a hook, and none works on the server.
    assert send!(owner, :post, hook, [{"origin", origin()}]).status == 404

    for headers <- wrong_origins(), path <- ["/sign-out", "/sign-in"] do
      assert send!(owner, :post, path, headers).status == 403
      assert send!(visitor(conn), :post, path, headers).status == 403
    end
  end

  test "K36-AC7 a browser keeps no copy of a page", %{conn: conn} do
    conn = conn |> visitor(session!()) |> send!(:get, "/tickets")
    assert get_resp_header(conn, "cache-control") == ["no-store"]
  end

  @tag :one_computer
  test "K36-AC12 on one computer, the new addresses are not there", %{conn: conn} do
    conn = %{conn | host: "localhost"}

    for {method, path} <- [
          {:get, "/health"},
          {:get, "/sign-in"},
          {:post, "/sign-in"},
          {:get, "/sign-in/callback"},
          {:post, "/sign-out"},
          {:get, "/sign-ins"}
        ],
        do: assert(send!(conn, method, path).status == 404)

    conn = send!(conn, :get, "/tickets")
    page = conn |> html_response(200) |> LazyHTML.from_document()
    assert page |> LazyHTML.query("#sign-out, a[href='/sign-ins']") |> Enum.to_list() == []
    assert get_resp_header(conn, "cache-control") == ["max-age=0, private, must-revalidate"]
  end

  test "K36-AC14 a computer needs its own key, and not the session", %{conn: conn} do
    key = Koba.PrivateFile.random()
    {:ok, code} = Computers.new_code("one", DateTime.utc_now())
    code = code.text |> String.replace("-", "") |> Computers.hash()
    {:ok, _} = Computers.add(code, Computers.hash(key), DateTime.utc_now())

    # The key of a computer gives no page.
    for headers <- [
          [{"authorization", "Bearer " <> key}],
          [{"sec-websocket-protocol", "phoenix, base64url.bearer.phx." <> Base.encode64(key)}]
        ],
        do: assert(send!(visitor(conn), :get, "/api/status", headers).status == 401)

    assert (conn |> visitor(key) |> send!(:get, "/tickets")).status == 302
  end
end
