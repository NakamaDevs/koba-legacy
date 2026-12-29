defmodule Koba.Tickets.ActivityTest do
  # Not async: the process has one name, and the agents use a shared connection.
  use Koba.DataCase, async: false

  import Koba.JidoFixture

  alias Koba.Tickets.Activity

  @moduletag :capture_log

  @turn [:jido, :agent_server, :turn]
  @save [:jido, :persistence, :operation]

  defp native(milliseconds), do: System.convert_time_unit(milliseconds, :millisecond, :native)

  defp event(name, milliseconds, metadata),
    do: :telemetry.execute(name, %{duration: native(milliseconds)}, metadata)

  defp swap(milliseconds, fields) do
    fields = Map.merge(%{operation: :compare_and_swap, agent_id: "example/repo#1"}, fields)
    event(@save ++ [:stop], milliseconds, fields)
  end

  defp failure(number, fields \\ %{}) do
    Map.merge(
      %{repository: "example/repo", number: number, kind: :other, type: :internal, code: nil},
      fields
    )
  end

  defp handlers,
    do: for(%{id: Activity} = handler <- :telemetry.list_handlers([]), do: handler.config)

  test "K45-AC9 the numbers, the average time, and the longest time are exact" do
    start_supervised!(Activity)
    empty = %{count: 0, failures: 0, average: 0.0, longest: 0.0}
    assert activity() == %{failures: [], turns: empty, saves: empty, already: 0}

    event(@turn ++ [:stop], 10, %{status: :ok})
    event(@turn ++ [:stop], 20, %{status: :ok})
    event(@turn ++ [:stop], 60, %{status: :error})
    swap(4, %{status: :ok})
    event(@save ++ [:exception], 8, %{operation: :compare_and_swap, status: :error})
    # A read of an agent is not a save.
    event(@save ++ [:stop], 500, %{operation: :load, status: :ok})

    assert %{turns: turns, saves: saves} = activity()
    assert turns == %{count: 3, failures: 1, average: 30.0, longest: 60.0}
    assert saves == %{count: 2, failures: 1, average: 6.0, longest: 8.0}
  end

  test "K45-AC9 two good turns and one failed turn of the real Jido" do
    start!()
    assert :ok = save(1)
    assert :ok = save(2)
    before = activity()
    assert %{count: 2, failures: 0} = before.turns
    assert before.saves.failures == 0

    refuse!("UPDATE")
    assert {:error, _} = save(1)

    page = eventually(fn -> if activity().turns.count == 3, do: activity() end)
    assert page.turns.failures == 1
    assert page.turns.longest >= page.turns.average and page.turns.average > 0
    assert page.saves.failures >= 1
    assert page.saves.count > before.saves.count
    assert [%{agent: "example/repo#1", kind: :database}] = page.failures
  end

  test "K45-AC10 an agent that is there is not a failure" do
    start!()
    assert :ok = save(1)
    assert %{already: 0} = activity()
    assert :ok = save(1)
    assert %{already: 1, saves: %{failures: 0}, failures: []} = activity()

    # In the save of a turn, a conflict is a failure.
    swap(1, %{status: :conflict, persistence_reason: :commit})
    assert %{already: 1, saves: %{failures: 1}} = activity()
  end

  test "K45-AC13 only the newest 100 failures stay, with the newest first" do
    start_supervised!(Activity)
    Activity.subscribe()
    for number <- 1..101, do: Activity.failed(failure(number))
    assert Enum.map(activity().failures, & &1.number) == Enum.to_list(101..2//-1)
    assert_received :jido_changed
  end

  test "K45-AC3 the last save of an agent decides if the database is the cause" do
    start_supervised!(Activity)
    swap(1, %{status: :error})
    Activity.failed(failure(2))
    Activity.failed(failure(1, %{kind: :no_answer}))
    swap(1, %{status: :error})
    Activity.failed(failure(1))
    # The next failure of the same agent can have another cause.
    Activity.failed(failure(1, %{kind: :not_started}))

    assert Enum.map(activity().failures, & &1.kind) == [
             :not_started,
             :database,
             :no_answer,
             :other
           ]
  end

  test "K45-AC2 a late answer gets its turn, also when the turn starts later" do
    start_supervised!(Activity)
    event(@turn ++ [:start], 0, %{signal_id: "s1", turn_id: "t1"})
    Activity.failed(failure(1, %{signal_id: "s1"}))
    Activity.failed(failure(2, %{signal_id: "s2"}))
    assert [%{turn_id: nil}, %{turn_id: "t1"}] = activity().failures
    event(@turn ++ [:start], 0, %{signal_id: "s2", turn_id: "t2"})
    assert [%{turn_id: "t2"}, %{turn_id: "t1"}] = activity().failures

    # A failed turn can end before its failure comes. A good turn leaves nothing.
    for {signal, status} <- [{"s3", :error}, {"s4", :ok}] do
      event(@turn ++ [:start], 0, %{signal_id: signal, turn_id: "turn of " <> signal})
      event(@turn ++ [:stop], 1, %{signal_id: signal, status: status})
    end

    Activity.failed(failure(3, %{signal_id: "s3"}))
    assert [%{turn_id: "turn of s3"} | _] = activity().failures
    assert :sys.get_state(Activity).open == %{}
  end

  test "K45-AC9 one handler is there after a crash, and none after the end" do
    pid = start_supervised!(Activity)
    assert handlers() |> Enum.uniq() == [pid]
    count = length(handlers())
    assert count == length(Activity.events())

    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    new = eventually(fn -> with pid when is_pid(pid) <- GenServer.whereis(Activity), do: pid end)
    _ = :sys.get_state(new)
    assert Enum.uniq(handlers()) == [new]
    assert length(handlers()) == count

    stop_supervised!(Activity)
    assert handlers() == []
  end

  test "without the process, a failure does nothing, and the page is empty" do
    assert Activity.failed(failure(1)) == :ok
    assert %{failures: [], already: 0} = Activity.read()
  end
end
