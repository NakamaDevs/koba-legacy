defmodule KobaWeb.ComputerSocketTest do
  @moduledoc "Who can connect to `/computer`. The requests are raw, to a real server on a free port."
  use Koba.DataCase, async: false

  import ExUnit.CaptureLog
  import Koba.ApiFixture, only: [key!: 0]
  import Koba.ConnectorFixture

  alias Koba.Computers
  alias Koba.Computers.Connections

  setup do
    {:ok, code} = Computers.new_code("one", DateTime.utc_now())
    key = Koba.PrivateFile.random()
    code_hash = code.text |> String.replace("-", "") |> Computers.hash()
    {:ok, id} = Computers.add(code_hash, Computers.hash(key), DateTime.utc_now())
    %{port: koba!(), key: key, id: id}
  end

  defp protocol(key), do: "phoenix, base64url.bearer.phx." <> Base.encode64(key, padding: false)

  defp headers(key, changes \\ %{}) do
    %{
      "host" => "127.0.0.1",
      "connection" => "Upgrade",
      "upgrade" => "websocket",
      "sec-websocket-version" => "13",
      "sec-websocket-key" => Base.encode64("0123456789abcdef"),
      "sec-websocket-protocol" => protocol(key)
    }
    |> Map.merge(changes)
    |> Map.reject(fn {_name, value} -> value == nil end)
  end

  # The status, and the open connection.
  defp request(port, headers, path \\ "/computer/websocket?vsn=2.0.0") do
    {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    lines = for {name, value} <- headers, do: "#{name}: #{value}\r\n"
    :ok = :gen_tcp.send(socket, ["GET #{path} HTTP/1.1\r\n", lines, "\r\n"])
    {:ok, "HTTP/1.1 " <> <<status::binary-3>> <> _} = :gen_tcp.recv(socket, 0, 5_000)
    {String.to_integer(status), socket}
  end

  defp status(port, headers), do: port |> request(headers) |> elem(0)

  # A frame of a client has a mask, and zeros change nothing.
  defp frame(text) do
    size = byte_size(text)

    length =
      cond do
        size < 126 -> <<1::1, size::7>>
        size < 65_536 -> <<1::1, 126::7, size::16>>
        true -> <<1::1, 127::7, size::64>>
      end

    <<1::1, 0::3, 1::4>> <> length <> <<0::32>> <> text
  end

  test "K34-AC11 only a correct key of a program on this computer connects", context do
    %{port: port, key: key} = context
    assert status(port, headers(key)) == 101
    assert status(port, headers(key, %{"host" => "localhost:#{port}"})) == 101

    for changes <- [
          %{"origin" => "http://127.0.0.1:#{port}"},
          %{"origin" => "null"},
          %{"origin" => "https://example.test"},
          %{"host" => "koba.example.test"},
          %{"host" => "computer.tail1234.ts.net"},
          %{"x-forwarded-for" => "192.0.2.1"},
          %{"forwarded" => "for=192.0.2.1"},
          %{"x-real-ip" => "127.0.0.1"},
          %{"tailscale-user-login" => "owner@example.test"}
        ],
        do: assert(status(port, headers(key, changes)) == 403)

    {_home, api_key} = key!()

    for wrong <- [api_key, Koba.PrivateFile.random(), "", key <> "a", String.slice(key, 1..-1//1)],
        do: assert(status(port, headers(wrong)) == 401)

    assert status(port, headers(key, %{"sec-websocket-protocol" => nil})) == 401
    assert status(port, headers(key, %{"sec-websocket-protocol" => "phoenix"})) == 401

    # The key in an address does not count.
    path = "/computer/websocket?vsn=2.0.0&auth_token=#{key}&token=#{key}"
    headers = headers(key, %{"sec-websocket-protocol" => nil})
    assert port |> request(headers, path) |> elem(0) == 401
    assert port |> request(headers(key), "/computer/longpoll?vsn=2.0.0") |> elem(0) == 404

    assert Connections.list() == []
    assert %{state: nil, last_seen_at: nil} = Computers.get(context.id)
  end

  test "K34-AC11 a request from another address gets no connection", %{key: key} do
    conn = Plug.Test.conn("GET", "/computer/websocket?vsn=2.0.0")

    conn =
      Enum.reduce(headers(key, %{"host" => nil}), conn, fn {n, v}, c ->
        Plug.Conn.put_req_header(c, n, v)
      end)

    conn = %{conn | host: "127.0.0.1", remote_ip: {192, 0, 2, 1}}
    assert KobaWeb.Endpoint.call(conn, []).status == 403
  end

  test "K34-AC5 K34-AC10 an error of the database is not a wrong key, and is not a page",
       context do
    # The page of errors for development shows each header, and this fixture has it.
    log =
      capture_log(fn ->
        Repo.query!("alter table computers rename to computers_away")
        {status, socket} = request(context.port, headers(context.key))
        assert status == 500
        {:ok, rest} = with {:error, :timeout} <- :gen_tcp.recv(socket, 0, 200), do: {:ok, ""}
        refute rest =~ context.key
      end)

    assert log =~ "The connection of a computer has an error: Postgrex.Error"
    refute log =~ context.key
    refute log =~ Base.encode64(context.key, padding: false)
  end

  test "K34-AC14 a text that is too long, or no message, closes only this connection", context do
    join = ~s(["1","1","computer","phx_join",{}])

    for text <- [
          "{",
          "[]",
          ~s({"a":1}),
          ~s(["1","2","computer","state",null]),
          ~s(["1","2","computer","state",{"id":"#{String.duplicate("a", 1_000_000)}"}])
        ] do
      log =
        capture_log(fn ->
          {101, socket} = request(context.port, headers(context.key))
          :ok = :gen_tcp.send(socket, frame(join))
          wait(fn -> Connections.list() == [context.id] end)
          :gen_tcp.send(socket, frame(text))
          wait(fn -> Connections.list() == [] end)
        end)

      refute log =~ context.key
      refute log =~ "aaaa"
    end

    assert Computers.get(context.id).state == nil
  end
end
