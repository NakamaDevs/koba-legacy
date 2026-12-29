defmodule KobaWeb.DevelopmentAccessTest do
  use ExUnit.Case, async: true

  alias KobaWeb.Access
  import Plug.Conn, only: [put_req_header: 3]
  import Plug.Test, only: [conn: 2]

  test "K63-AC1 development tools only allow a direct local request with opt-in" do
    local = conn(:get, "http://localhost:4198/tidewave/mcp")
    assert Access.dev_tools?(local, :dev, true, false)
    refute Access.dev_tools?(local, :dev, false, false)
    refute Access.dev_tools?(local, :dev, true, true)

    for build <- [:local, :test, :prod] do
      refute Access.dev_tools?(local, build, true, false)
    end

    for remote <- [
          %{local | remote_ip: {192, 0, 2, 1}},
          %{local | host: "example.test"},
          put_req_header(local, "x-forwarded-for", "127.0.0.1"),
          put_req_header(local, "forwarded", "for=127.0.0.1"),
          put_req_header(local, "tailscale-user-login", "example")
        ] do
      refute Access.dev_tools?(remote, :dev, true, false)
    end
  end

  test "K63-AC1 test builds exclude the Phoenix tool" do
    refute Code.ensure_loaded?(Tidewave)
  end
end
