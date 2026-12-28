defmodule KobaWeb.ComputerAccessTest do
  @moduledoc """
  A connector from another computer, through a proxy with HTTPS. `computer_socket_test.exs` has the rules of
  one computer. See `docs/specs/k36-sign-in-to-the-server.md`.
  """
  use Koba.DataCase, async: false

  import Koba.ConnectorFixture
  import Koba.ServerFixture

  alias Koba.{Computers, Connector, SignIn}
  alias Koba.Computers.Connections

  setup {Koba.FolderFixture, :folder}

  @forwarded [
    {"x-forwarded-for", "192.0.2.7"},
    {"x-forwarded-proto", "https"},
    {"x-real-ip", "192.0.2.7"},
    {"forwarded", "for=192.0.2.7;proto=https"}
  ]

  defp key! do
    {:ok, code} = Computers.new_code("one", DateTime.utc_now())
    key = Koba.PrivateFile.random()
    code = code.text |> String.replace("-", "") |> Computers.hash()
    {:ok, _id} = Computers.add(code, Computers.hash(key), DateTime.utc_now())
    key
  end

  defp status(port, key, changes) do
    protocol = if key, do: "phoenix, base64url.bearer.phx." <> Base.encode64(key, padding: false)

    headers =
      %{
        "host" => host(),
        "connection" => "Upgrade",
        "upgrade" => "websocket",
        "sec-websocket-version" => "13",
        "sec-websocket-key" => Base.encode64("0123456789abcdef"),
        "sec-websocket-protocol" => protocol
      }
      |> Map.merge(Map.new(@forwarded))
      |> Map.merge(changes)

    {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    lines = for {name, value} <- headers, value, do: "#{name}: #{value}\r\n"

    :ok =
      :gen_tcp.send(socket, ["GET /computer/websocket?vsn=2.0.0 HTTP/1.1\r\n", lines, "\r\n"])

    {:ok, "HTTP/1.1 " <> <<status::binary-3>> <> _} = :gen_tcp.recv(socket, 0, 5_000)
    :gen_tcp.close(socket)
    String.to_integer(status)
  end

  test "K36-AC14 the server needs its name and a key, and no origin" do
    server!()
    port = koba!()
    key = key!()
    assert status(port, key, %{}) == 101
    assert status(port, key, %{"host" => String.upcase(host())}) == 101

    for changes <- [
          %{"host" => "localhost"},
          %{"host" => "127.0.0.1"},
          %{"host" => "other.example.test"},
          %{"origin" => origin()},
          %{"origin" => "null"}
        ],
        do: assert(status(port, key, changes) == 403, inspect(changes))

    # The session of the owner is not a key.
    session = %{"cookie" => "#{SignIn.cookie()}=#{session!()}"}
    for changes <- [%{}, session], do: assert(status(port, nil, changes) == 401)
    assert status(port, Koba.PrivateFile.random(), session) == 401
  end

  test "K36-AC14 one computer refuses the same request" do
    port = koba!()
    key = key!()
    assert status(port, key, %{}) == 403
    assert status(port, key, %{"host" => "localhost"}) == 403
  end

  # The certificate is for `localhost`, so this server has this name.
  test "K36-AC14 a connector works through a proxy with HTTPS", %{tmp_dir: root} do
    server!(host: "localhost")
    start_supervised!(Connections)
    name = {:Extension, {2, 5, 29, 17}, false, [dNSName: ~c"localhost"]}
    kind = [key: {:namedCurve, :secp256r1}, digest: :sha256]
    side = %{root: kind, intermediates: [], peer: kind}
    chain = %{side | peer: [extensions: [name]] ++ kind}
    data = :public_key.pkix_test_data(%{server_chain: chain, client_chain: side})

    # What a proxy does: it ends HTTPS, and it adds its headers.
    proxy = fn conn ->
      KobaWeb.Endpoint.call(
        %{conn | scheme: :http, req_headers: @forwarded ++ conn.req_headers},
        []
      )
    end

    options =
      [plug: {Koba.ApiFixture, proxy}, scheme: :https, ip: {127, 0, 0, 1}, port: 0] ++
        [startup_log: false, thousand_island_options: [transport_options: data.server_config]]

    server = start_supervised!({Bandit, options}, id: :https)
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    one = computer!(root, "one", "https://localhost:#{port}")
    more = [cacerts: data.client_config[:cacerts]]

    {:ok, code} = Computers.new_code("one", DateTime.utc_now())
    assert {:error, _text} = Connector.add("AAAA-BBBB-CCCC-DDDD", options(one, more))
    assert Connector.add(code.text, options(one, more)) == :ok
    id = Computers.by_key(key(one))
    connect!(one, id, more)
    assert [%{"folder" => "work/one"}] = Computers.get(id).state.clones
  end
end
