defmodule Koba.QueueRecoveryTest do
  use Koba.DataCase, async: false

  alias Koba.Work.Server

  @moduletag :capture_log

  setup do
    parent = self()

    check = fn ->
      send(parent, {:checking, self()})

      receive do
        :done -> []
        :crash -> exit(:probe_failed)
      end
    end

    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    server = start_supervised!({Server, tick: nil, check_places: check, retry_places_ms: 10})
    %{server: server}
  end

  test "K59-AC1 several requests during a check give one follow-up", %{server: server} do
    :ok = Server.places()
    assert_receive {:checking, first}, 1_000
    for _ <- 1..5, do: Server.places()
    _ = :sys.get_state(server)
    refute_received {:checking, _}
    send(first, :done)
    assert_receive {:checking, second}, 1_000
    refute first == second
    send(second, :done)
    refute_receive {:checking, _}, 100
  end

  test "K59-AC2 a crash gets a single delayed retry and a later request still works" do
    :ok = Server.places()
    assert_receive {:checking, first}, 1_000
    send(first, :crash)
    assert_receive {:checking, retry}, 1_000
    send(retry, :crash)
    refute_receive {:checking, _}, 120
    :ok = Server.places()
    assert_receive {:checking, last}, 1_000
    send(last, :done)
  end

  test "K59-AC3 the timer stops only its own check and late messages are harmless", %{
    server: server
  } do
    :ok = Server.places()
    assert_receive {:checking, first}, 1_000
    monitor = Process.monitor(first)
    %{probe: %{ref: ref}} = :sys.get_state(server)
    send(server, {:places_timeout, ref})
    assert_receive {:DOWN, ^monitor, :process, ^first, :killed}, 1_000
    assert_receive {:checking, retry}, 1_000
    send(server, {:places_timeout, ref})
    send(server, {ref, {:ok, ["not-a-run"]}})
    assert %{probe: %{pid: ^retry}} = :sys.get_state(server)
    send(retry, :done)
    refute_receive {:checking, _}, 100
  end
end
