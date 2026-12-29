defmodule KobaWeb.EndpointPrivateSiteTest do
  @moduledoc "The private site on a real connection. See `docs/specs/k81-private-site.md`."
  use KobaWeb.ConnCase, async: false

  import Koba.ServerFixture

  @loopback {127, 0, 0, 1}
  # A listener for IPv6 and IPv4 gives this form of an IPv4 address.
  @mapped {0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 1}
  @surfaces ["/tickets", "/robots.txt", "/sign-in", "/api/status", "/live/websocket"] ++
              ["/live/longpoll", "/computer/websocket", "/health"] ++
              ["/tickets/example/repo/7/evidence/run/attempt/0"]

  setup do
    start_supervised!(Koba.Jido)
    before = Application.fetch_env!(:koba, :private_site_peers)
    on_exit(fn -> Application.put_env(:koba, :private_site_peers, before) end)
  end

  defp listen!(address) do
    options = [plug: KobaWeb.Endpoint, ip: address, port: 0, startup_log: false]
    server = start_supervised!({Bandit, options}, id: :site)
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    port
  end

  defp status(port, path, host, headers \\ []) do
    {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    lines = for {name, value} <- headers, do: "#{name}: #{value}\r\n"

    :ok =
      :gen_tcp.send(socket, [
        "GET #{path} HTTP/1.1\r\nhost: #{host}\r\nconnection: close\r\n",
        lines,
        "\r\n"
      ])

    {:ok, "HTTP/1.1 " <> <<status::binary-3>> <> _} = :gen_tcp.recv(socket, 0, 5_000)
    :gen_tcp.close(socket)
    String.to_integer(status)
  end

  test "K81-AC2 a real peer that is not approved reaches no surface, also with forged headers" do
    server!()
    Application.put_env(:koba, :private_site_peers, [{192, 0, 2, 7}])
    port = listen!(@loopback)

    forged = [
      {"x-forwarded-for", "192.0.2.7"},
      {"x-real-ip", "192.0.2.7"},
      {"forwarded", "for=192.0.2.7"},
      {"tailscale-user-login", "owner@example.test"},
      {"cookie", "#{Koba.SignIn.cookie()}=#{session!()}"}
    ]

    for path <- @surfaces,
        headers <- [[], forged],
        do: assert(status(port, path, host(), headers) == 403, path)
  end

  test "K81-AC2 an approved IPv4 peer passes a listener for IPv6 and IPv4" do
    server!()
    port = listen!(@mapped)

    for peers <- [[@loopback], [@mapped]] do
      Application.put_env(:koba, :private_site_peers, peers)
      assert status(port, "/robots.txt", host()) == 200
      assert status(port, "/tickets", host()) == 302
      assert status(port, "/tickets", "other.example.test") == 403
    end

    Application.put_env(:koba, :private_site_peers, [])
    assert status(port, "/robots.txt", host()) == 403
  end

  test "K81-AC4 only the health check of the container needs no approved peer" do
    server!()
    Application.put_env(:koba, :private_site_peers, [])

    for address <- [@loopback, @mapped] do
      port = listen!(address)
      assert status(port, "/health", "127.0.0.1:#{port}") == 200
      # This is the name of the site, so a gateway sent it.
      assert status(port, "/health", host()) == 403

      for path <- @surfaces -- ["/health"],
          do: assert(status(port, path, "127.0.0.1:#{port}") == 403, path)

      stop_supervised!(:site)
    end

    # Another container is not this one.
    other =
      Plug.Test.conn(:get, "/health")
      |> Map.put(:host, "127.0.0.1")
      |> Plug.Test.put_peer_data(%{address: {172, 20, 0, 3}, port: 1234, ssl_cert: nil})

    assert %{status: 403} = KobaWeb.Endpoint.call(other, [])
  end

  test "K81-AC5 one computer needs no list of peers" do
    Application.put_env(:koba, :private_site_peers, [])
    port = listen!(@loopback)
    assert status(port, "/robots.txt", "localhost") == 200
    assert status(port, "/api/status", "localhost") in [200, 401]
  end
end
