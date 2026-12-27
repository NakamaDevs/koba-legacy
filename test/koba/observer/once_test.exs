defmodule Koba.Observer.OnceTest do
  @moduledoc "The read of one repository for a start. See `docs/specs/k31-act-from-outside.md`."
  use Koba.DataCase, async: false

  import ExUnit.CaptureLog
  import Koba.ApiFixture

  alias Koba.Observer
  alias Koba.Observer.Once

  setup do
    start_supervised!(Koba.Jido)
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    observe!([issue(1)])
    :ok
  end

  test "K31-AC3 one read brings a new ticket" do
    tracker!([issue(1), issue(2)])
    start_supervised!(Once)
    assert :ok = Once.read("example/repo")
    assert_received {:tracker, "example/repo"}
    assert Enum.map(Observer.report("example/repo").tickets, & &1.number) == [1, 2]
  end

  test "K31-AC4 a second read of the same repository must wait" do
    tracker!([issue(1)])
    start_supervised!({Once, pause: 10_000})
    assert :ok = Once.read("example/repo")
    assert {:error, {:early, seconds}} = Once.read("example/repo")
    assert seconds in 1..10
    # Another repository has its own time.
    assert :ok = Once.read("example/other")
    assert_received {:tracker, "example/repo"}
    assert_received {:tracker, "example/other"}
    refute_received {:tracker, _}
  end

  test "K31-AC4 the next read can start after the pause" do
    tracker!([issue(1)])
    start_supervised!({Once, pause: 0})
    for _ <- 1..2, do: assert(:ok = Once.read("example/repo"))
    for _ <- 1..2, do: assert_received({:tracker, "example/repo"})
  end

  test "K31-AC4 an error, a crash, and a slow tracker change nothing, and also count" do
    before = Observer.report("example/repo")

    for {tracker, number} <- [
          {fn _ -> {:error, :synthetic} end, 1},
          {fn _ -> raise "Synthetic" end, 2},
          {fn _ -> receive(do: (:never -> :ok)) end, 3}
        ] do
      tracker!(tracker)
      start_supervised!({Once, limit: 200}, id: number)
      capture_log(fn -> assert {:error, :failed} = Once.read("example/repo") end)
      assert {:error, {:early, _}} = Once.read("example/repo")
      assert_received {:tracker, _}
      refute_received {:tracker, _}
      stop_supervised!(number)
    end

    assert Observer.report("example/repo") == before
  end
end
