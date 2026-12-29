defmodule KobaWeb.PrivateSiteConfigTest do
  @moduledoc "The setting `KOBA_PRIVATE_SITE_PEERS`. See `docs/specs/k81-private-site.md`."
  use ExUnit.Case, async: false

  @name "KOBA_PRIVATE_SITE_PEERS"
  @server %{
    "KOBA_SERVER" => "true",
    "PHX_HOST" => "koba.example.test",
    "DATABASE_URL" => "ecto://invented:password@db.example.test/koba",
    "SECRET_KEY_BASE" => String.duplicate("invented", 8)
  }

  # The real file reads the environment of the program, so the old values come back at once.
  defp peers(value, environment \\ @server, build \\ :prod) do
    environment = Map.put(environment, @name, value)
    before = Map.new(environment, fn {name, _value} -> {name, System.get_env(name)} end)
    System.put_env(environment)

    try do
      "config/runtime.exs"
      |> Config.Reader.read!(env: build)
      |> get_in([:koba, :private_site_peers])
    after
      System.put_env(before)
    end
  end

  test "K81-AC1 exact addresses are peers" do
    assert peers("172.20.0.2") == [{172, 20, 0, 2}]

    assert peers(" 172.20.0.2 , fd00::2,127.0.0.1,172.20.0.2") ==
             [{172, 20, 0, 2}, {0xFD00, 0, 0, 0, 0, 0, 0, 2}, {127, 0, 0, 1}]

    assert peers("::ffff:172.20.0.2") == [{172, 20, 0, 2}]
  end

  test "K81-AC1 a missing list approves no peer" do
    for value <- [nil, "", "  "], do: assert(peers(value) == [])
  end

  test "K81-AC1 an open, a wide, or a malformed address stops the start and stays out of the error" do
    wrong =
      ~w(0.0.0.0 :: ::ffff:0.0.0.0 0:0:0:0:0:0:0:0 255.255.255.255 224.0.0.1 ff02::1 * all) ++
        ~w(172.20.0.0/16 172.20.0.2/32 fd00::/8 172.20.0.2-9 172.20.0.* 172.20.0 172.1 2886991874) ++
        ~w(0xac.20.0.2 010.0.0.1 256.0.0.1 proxy.example.test 172.20.0.2:4000 [fd00::2] fe80::1%en0) ++
        ["172.20.0.2,", ",", "172.20.0.2,,172.20.0.3", "172.20.0.2 172.20.0.3"] ++
        ["172.20.0.2,0.0.0.0", "172.20.0.2\n172.20.0.3"]

    for value <- wrong do
      error = assert_raise RuntimeError, fn -> peers(value) end
      assert error.message =~ @name
      # The error can have a comma or a short word of its own.
      if String.length(value) > 3, do: refute(error.message =~ value)
    end
  end

  test "K81-AC5 only a server reads the setting" do
    assert peers("0.0.0.0", %{@server | "KOBA_SERVER" => nil}) == nil
    assert peers("0.0.0.0", %{"KOBA_SERVER" => nil}, :dev) == nil
    local = %{"KOBA_SERVER" => nil, "SECRET_KEY_BASE" => String.duplicate("invented", 8)}
    assert peers("0.0.0.0", local, :local) == nil
  end
end
