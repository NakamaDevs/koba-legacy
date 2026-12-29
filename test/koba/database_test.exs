defmodule Koba.DatabaseTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Koba.Database

  test "only an outage gets another try" do
    outage = %DBConnection.ConnectionError{message: "tcp recv (secret.example.test): timeout"}
    assert Database.outage?(outage)
    assert Database.outage?(%Postgrex.Error{postgres: %{code: :cannot_connect_now}})
    refute Database.outage?(%Postgrex.Error{postgres: %{code: :undefined_column}})
    assert_raise ArgumentError, fn -> Database.attempt(fn -> raise ArgumentError end) end

    log =
      capture_log(fn ->
        assert {:error, :outage} = Database.attempt(fn -> raise outage end)
      end)

    assert log =~ "The database does not answer"
    refute log =~ "secret"
  end

  test "K46-AC8 the wait grows up to a limit, and the work gives its value" do
    assert Database.first() == 1_000
    waits = Enum.scan(1..7, 1_000, fn _, wait -> Database.longer(wait) end)
    assert waits == [2_000, 4_000, 8_000, 16_000, 30_000, 30_000, 30_000]
    tries = :counters.new(1, [])

    capture_log(fn ->
      value =
        Database.wait(
          fn ->
            :counters.add(tries, 1, 1)
            if :counters.get(tries, 1) < 3, do: raise(%DBConnection.ConnectionError{message: ""})
            :value
          end,
          5
        )

      assert {value, :counters.get(tries, 1)} == {:value, 3}
    end)
  end
end
