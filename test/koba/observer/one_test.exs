defmodule Koba.Observer.OneTest do
  @moduledoc "The read of one ticket. See `docs/specs/k90-one-true-state.md`."
  use Koba.DataCase, async: false

  import ExUnit.CaptureLog
  import Koba.ApiFixture, only: [issue: 1, issue: 2, observe!: 1, close!: 1]

  alias Koba.{Board, Observer, Repo}
  alias Koba.Observer.One

  @closed_at ~U[2026-12-28 09:00:00.123Z]

  setup do
    start_supervised!(Koba.Jido)
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    observe!([issue(1), issue(2)])
    on_exit(fn -> Application.delete_env(:koba, :read_one) end)
    :ok
  end

  # The tracker gives this answer for each ticket, and tells the test.
  defp tracker!(answer) do
    test = self()

    Application.put_env(:koba, :read_one, fn repository, number, _config ->
      send(test, {:asked, repository, number})
      if is_function(answer), do: answer.(), else: answer
    end)
  end

  defp one(number, closed_at \\ nil, fields \\ []),
    do: {:ok, %{issue: issue(number, fields), tags: [], closed_at: closed_at}}

  defp start!(options \\ []), do: start_supervised!({One, options})

  defp state(number) do
    {:ok, ticket} = Board.ticket("example/repo", number)
    ticket.finding.state
  end

  defp open, do: Enum.map(Observer.report("example/repo").tickets, & &1.number)

  test "K55-AC20 a read of all that started before does not bring back the old state" do
    start!()
    tracker!(one(1, @closed_at))

    # The read of all has its answer from the time before the ticket closed.
    :ok =
      Observer.observe("example/repo", fn _ ->
        assert One.read("example/repo", 1) == :ok
        {:ok, %{issues: [issue(1), issue(2)], tags: []}}
      end)

    assert state(1) == :done
    assert open() == [2]
    assert Board.closed_at("example/repo", 1) == ~U[2026-12-28 09:00:00Z]
  end

  test "K55-AC20 a read of all that started after it is the newer one" do
    start!()
    tracker!(one(1, @closed_at))
    assert One.read("example/repo", 1) == :ok
    assert open() == [2]
    observe!([issue(1), issue(2)])
    assert open() == [1, 2]
    refute state(1) == :done
  end

  test "K55-AC20 a ticket that opened again is open, also with an older list of closed ones" do
    start!()
    observe!([issue(2)])
    close!(1)
    assert state(1) == :done
    tracker!(one(1, nil, title: "Open again"))
    assert One.read("example/repo", 1) == :ok
    refute state(1) == :done
    assert open() == [2, 1]
    assert {:ok, %{title: "Open again"}} = Board.ticket("example/repo", 1)
  end

  test "one ticket has at most one read in 10 seconds, and nothing else is read" do
    start!()
    tracker!(one(1))
    assert One.read("example/repo", 1) == :ok
    assert {:error, {:early, seconds} = early} = One.read("Example/Repo", "1")
    assert seconds in 1..10
    assert One.text(early) =~ ~r/The next read is possible in \d+ second/
    assert_received {:asked, "example/repo", "1"}
    refute_received {:asked, _, _}

    # Another ticket has its own time.
    tracker!(one(2))
    assert One.read("example/repo", 2) == :ok
    assert_received {:asked, "example/repo", "2"}
  end

  test "all tickets together have a limit" do
    start!(most: 1)
    tracker!(one(1))
    assert One.read("example/repo", 1) == :ok
    assert {:error, {:early, seconds}} = One.read("example/repo", 2)
    assert seconds in 11..60
    assert_received {:asked, _, "1"}
    refute_received {:asked, _, _}
  end

  test "two callers at the same time get the same read" do
    start!()
    test = self()

    tracker!(fn ->
      send(test, {:reads, self()})
      receive(do: (:go -> one(1)))
    end)

    first = Task.async(fn -> One.read("example/repo", 1) end)
    assert_receive {:reads, reader}, 5_000
    second = Task.async(fn -> One.read("example/repo", 1) end)
    # The process has the second question before the answer comes.
    wait_for_callers(2)
    send(reader, :go)
    assert Task.await_many([first, second]) == [:ok, :ok]
    assert_received {:asked, _, _}
    refute_received {:asked, _, _}
  end

  defp wait_for_callers(count) do
    callers = for {_, read} <- :sys.get_state(One).running, from <- read.from, do: from
    if length(callers) < count, do: wait_for_callers(count)
  end

  test "K55-AC12 a failed read keeps the state and says why, until a good one" do
    start!(pause: 0)
    before = Board.ticket("example/repo", 1)
    tracker!({:error, "no network"})
    log = capture_log(fn -> assert {:error, "" <> _} = One.read("example/repo", 1) end)
    assert log =~ "read of example/repo 1 failed"
    assert Board.ticket("example/repo", 1) == before
    assert %{problem: "" <> problem, read_at: %DateTime{}} = One.last("example/repo", 1)
    assert One.text(problem) =~ "Koba could not read this ticket: "

    tracker!(one(1))
    assert One.read("example/repo", 1) == :ok
    assert %{problem: nil} = One.last("example/repo", 1)

    # A good read of all tickets after the failure also ends it.
    tracker!({:error, "no network"})
    capture_log(fn -> One.read("example/repo", 1) end)
    earlier = DateTime.add(DateTime.utc_now(), -5)
    Repo.update_all(Koba.Tickets.Read, set: [tried_at: earlier, started_at: earlier])
    observe!([issue(1), issue(2)])
    assert %{problem: nil} = One.last("example/repo", 1)
  end

  test "a read that takes too long ends, and an error of Koba too" do
    start!(limit: 50, pause: 0)
    tracker!(fn -> Process.sleep(:infinity) end)
    assert One.read("example/repo", 1) == {:error, "it took too long"}
    # The usual limit from here, because a busy computer needs more than 50 ms.
    stop_supervised!(One)
    start!(pause: 0)
    tracker!(fn -> exit(:broken) end)
    capture_log(fn -> assert One.read("example/repo", 1) == {:error, "Koba had an error"} end)
    tracker!(one(1))
    assert One.read("example/repo", 1) == :ok
  end

  test "a number that the tracker does not have makes no row" do
    start!()
    tracker!({:error, :not_found})
    assert One.read("example/repo", 99) == {:error, :not_found}
    assert Repo.aggregate(Koba.Tickets.Read, :count) == 0
  end

  test "without its process, the read gives an error" do
    assert One.read("example/repo", 1) == {:error, "Koba is busy"}
  end
end
