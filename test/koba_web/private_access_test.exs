defmodule KobaWeb.PrivateAccessTest do
  use KobaWeb.ConnCase, async: false

  import Koba.ServerFixture
  alias Koba.{Computers, SignIn}
  alias KobaWeb.Endpoint

  @peer {100, 64, 0, 9}
  @evidence "/tickets/example/repo/7/evidence/run/attempt/0"
  @channel "/computer/websocket?vsn=2.0.0"

  setup do
    settings = server!()
    start_supervised!(Koba.Jido)
    previous = Application.fetch_env(:koba, :private_site_peers)
    Application.put_env(:koba, :private_site_peers, [@peer])

    on_exit(fn ->
      case previous do
        {:ok, peers} -> Application.put_env(:koba, :private_site_peers, peers)
        :error -> Application.delete_env(:koba, :private_site_peers)
      end
    end)

    %{settings: settings}
  end

  defp request(path, peer, session \\ nil) do
    conn = Plug.Test.conn(:get, path) |> visitor(session)

    # The test adapter needs the raw Host header for a WebSocket upgrade.
    %{conn | remote_ip: peer, req_headers: [{"host", host()} | conn.req_headers]}
    |> Plug.Test.put_peer_data(%{address: peer, port: 1234, ssl_cert: nil})
  end

  # The real endpoint must have the check, so no test adds it.
  defp dispatch_private(conn), do: Endpoint.call(conn, [])

  defp channel(peer, key) do
    request(@channel, peer)
    |> put_req_header("connection", "Upgrade")
    |> put_req_header("upgrade", "websocket")
    |> put_req_header("sec-websocket-version", "13")
    |> put_req_header("sec-websocket-key", Base.encode64("0123456789abcdef"))
    |> put_req_header(
      "sec-websocket-protocol",
      "phoenix, base64url.bearer.phx." <> Base.encode64(key, padding: false)
    )
  end

  test "K81-AC2 only the configured host and the actual approved peer reach the site" do
    session = session!()

    for path <- [
          "/health",
          "/robots.txt",
          "/sign-in",
          "/tickets",
          @evidence,
          "/api/status",
          "/live/websocket",
          "/live/longpoll",
          @channel
        ],
        peer <- [{192, 168, 1, 2}, {100, 64, 0, 10}, {127, 0, 0, 1}] do
      conn = request(path, peer, session)

      forged =
        %{conn | remote_ip: @peer}
        |> put_req_header("x-forwarded-for", "100.64.0.9")
        |> put_req_header("forwarded", "for=100.64.0.9")
        |> put_req_header("tailscale-user-login", "owner@example.test")

      assert %{halted: true, status: 403, resp_body: ""} = dispatch_private(forged)
    end

    allowed = request("/health", @peer)
    assert %{status: 403} = dispatch_private(%{allowed | host: "other.example.test"})
    assert %{status: 200} = dispatch_private(allowed)
    Application.put_env(:koba, :private_site_peers, [])
    assert %{status: 403} = dispatch_private(allowed)
    Application.delete_env(:koba, :private_site_peers)
    assert %{status: 403} = dispatch_private(allowed)
  end

  test "K81-AC2 a name gives no session and a revoked session gives no access", %{
    settings: settings
  } do
    forged =
      request("/api/status", @peer)
      |> put_req_header("tailscale-user-login", "owner@example.test")

    assert %{status: 401} = dispatch_private(forged)

    session = session!()
    assert %{status: 200} = dispatch_private(request("/tickets", @peer, session))
    assert %{status: 200} = dispatch_private(request("/api/status", @peer, session))
    # K64 keeps local media off the server even with a session.
    assert %{status: 403} = dispatch_private(request(@evidence, @peer, session))

    SignIn.close(SignIn.find(settings, session, DateTime.utc_now()).id_hash)
    assert %{status: 302} = dispatch_private(request("/tickets", @peer, session))
    assert %{status: 302} = dispatch_private(request(@evidence, @peer, session))
    assert %{status: 401} = dispatch_private(request("/api/status", @peer, session))
    live = request("/live/websocket", @peer, session) |> put_req_header("origin", origin())
    assert %{status: 401} = dispatch_private(live)
  end

  test "K81-AC2 the connector also needs its own current key" do
    {:ok, code} = Computers.new_code("one", DateTime.utc_now())
    key = Koba.PrivateFile.random()
    code_hash = code.text |> String.replace("-", "") |> Computers.hash()
    {:ok, id} = Computers.add(code_hash, Computers.hash(key), DateTime.utc_now())

    assert %{status: 403} = dispatch_private(channel({100, 64, 0, 10}, key))
    assert %{status: 401} = dispatch_private(channel(@peer, session!()))
    assert %{state: :upgraded} = dispatch_private(channel(@peer, key))
    browser = put_req_header(channel(@peer, key), "origin", origin())
    assert %{status: 403} = dispatch_private(browser)
    Computers.remove(id)
    assert %{status: 401} = dispatch_private(channel(@peer, key))
  end
end
