defmodule Koba.AloneTest do
  use ExUnit.Case, async: false

  alias Koba.Alone

  @moduletag :capture_log

  test "K51-AC8 a second Koba with the same database does not start" do
    Process.flag(:trap_exit, true)
    first = start_supervised!({Alone, [wait: 0]})

    assert {:error, {:shutdown, text}} = Alone.start_link(wait: 0)
    assert text =~ "Another Koba uses this database"

    # The next one gets the lock when the first one ends.
    ref = Process.monitor(first)
    stop_supervised!(Alone)
    assert_receive {:DOWN, ^ref, :process, ^first, _}
    assert {:ok, second} = Alone.start_link(wait: 30_000)
    GenServer.stop(second)
  end

  test "K51-AC8 a lost connection does not stop Koba, and it gets the lock again" do
    Process.flag(:trap_exit, true)
    first = start_supervised!({Alone, [wait: 30_000]})
    %{connection: connection} = :sys.get_state(first)
    %{rows: [[id]]} = Postgrex.query!(connection, "SELECT pg_backend_pid()", [])

    config = Keyword.take(Koba.Repo.config(), ~w(username password hostname port database)a)
    admin = start_supervised!({Postgrex, config})
    Postgrex.query!(admin, "SELECT pg_terminate_backend($1)", [id])

    # The first query after this can still see the old connection.
    assert Enum.find(1..100, fn _ ->
             match?(
               {:ok, %{rows: [[new]]}} when new != id,
               Postgrex.query(connection, "SELECT pg_backend_pid()", [])
             )
           end)

    assert Process.info(first)
    assert {:error, {:shutdown, _}} = Alone.start_link(wait: 0)
  end

  test "K51-AC8 an error of the database is not another Koba, so Koba waits" do
    Process.flag(:trap_exit, true)
    {:ok, answers} = Agent.start_link(fn -> [:error, :error, :error] end)

    # A database that is too slow for the first queries, and then gives the lock.
    query = fn connection, sql, parameters ->
      case Agent.get_and_update(answers, &Enum.split(&1, 1)) do
        [:error] -> {:error, %DBConnection.ConnectionError{message: "too slow"}}
        [] -> Postgrex.query(connection, sql, parameters)
      end
    end

    assert {:ok, pid} = Alone.start_link(wait: 0, query: query, again: 10)
    assert {:error, {:shutdown, _}} = Alone.start_link(wait: 0)
    GenServer.stop(pid)
  end
end
