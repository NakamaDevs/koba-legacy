defmodule Koba.Tickets.StoreFailuresTest do
  @moduledoc """
  Each failure of a save is in the memory of Koba, and the caller gets the same answer or exit as without it.
  The answers here come from the code before `docs/specs/k45-see-what-jido-does.md`.
  """
  # Not async: the agents use a shared connection.
  use Koba.DataCase, async: false

  import Koba.JidoFixture

  alias Koba.Tickets.{Activity, Store}

  @moduletag :capture_log

  defp only! do
    assert [failure] = activity().failures
    failure
  end

  test "K45-AC3 an agent that did not start" do
    start_supervised!(Activity)
    assert {:error, %Jido.Error.ValidationError{}} = save(1)
    assert %{kind: :not_started, agent: "example/repo#1", turn_id: nil} = only!()
  end

  test "K45-AC3 Jido refuses the data" do
    start!()
    assert {:error, {:not_committed, turn}} = Store.save("example/repo", 1, "no map")
    assert %{kind: :refused, type: :validation_error, turn_id: id} = only!()
    assert id == turn.turn_id
  end

  test "K45-AC3 the database refuses a new agent" do
    start!()
    refuse!("INSERT")
    assert {:error, _reason} = save(1)
    assert %{kind: :database, turn_id: nil} = only!()
  end

  test "K45-AC2 K45-AC3 the database refuses the save of a turn" do
    start!()
    assert :ok = save(1)
    refuse!("UPDATE")
    assert {:error, {:not_committed, turn}} = save(1)
    assert %{kind: :database, turn_id: id} = only!()
    assert id == turn.turn_id
    assert is_binary(id)

    # Jido does not know if the write is there, so it takes no other one. Koba remembers this failure, asks Jido
    # for the repair, and saves one more time (K110).
    accept!()
    assert :ok = save(1)
    assert [%{kind: :not_started}, %{kind: :database}] = activity().failures
  end

  test "K45-AC2 K45-AC3 the database takes no write at all" do
    start!()
    assert :ok = save(1)
    refuse!("UPDATE", "undefined_table")
    # This answer does not have the turn.
    assert {:error, %Jido.Error.ExecutionError{}} = save(1)
    assert %{kind: :database, turn_id: id} = only!()
    assert is_binary(id)
  end

  test "K45-AC3 a step that crashes keeps its reason, and the caller gets the same crash" do
    start_supervised!(Activity)
    place = %{repository: "example/repo", number: 1}

    # Jido makes an answer of each crash that a test can cause in the start of an agent, so the crash is invented.
    for kind <- [:not_started, :refused, :other] do
      assert catch_exit(Store.watch(place, kind, fn -> exit(:invented) end)) == :invented
      assert_raise RuntimeError, "x", fn -> Store.watch(place, kind, fn -> raise "x" end) end
      assert [%{kind: ^kind}, %{kind: ^kind} | _] = activity().failures
    end

    late = {:timeout, {GenServer, :call, []}}
    assert catch_exit(Store.watch(place, :not_started, fn -> exit(late) end)) == late
    assert [%{kind: :late, type: :timeout} | _] = activity().failures
  end

  test "K45-AC3 a turn that does not end in time" do
    start!()
    assert :ok = save(1)
    # One turn makes many writes.
    slow!("UPDATE", 0.1)
    assert {:timeout, {:gen_statem, :call, _}} = catch_exit(save(1, 100))
    assert %{kind: :no_answer, type: :timeout, turn_id: id} = only!()
    assert is_binary(id)
    # The turn ends well later, and the failure stays.
    eventually(fn -> activity().turns.count == 2 end)
    assert %{turns: %{failures: 0}, failures: [%{kind: :no_answer}]} = activity()
  end

  test "K45-AC4 the private text of an error is not in the memory" do
    start!()
    assert :ok = save(1)
    refuse!("UPDATE")
    assert {:error, reason} = save(1)
    # The error itself has the text, so this test can fail.
    assert inspect(reason, limit: :infinity, printable_limit: :infinity) =~ title()
    assert %{kind: :database} = only!()

    state = inspect(:sys.get_state(Activity), limit: :infinity, printable_limit: :infinity)
    for text <- private(), do: refute(state =~ text)
  end

  test "K45-AC3 a save works without the memory" do
    start_supervised!(Koba.Jido)
    assert :ok = save(1)
    assert {:error, _} = Store.save("example/repo", 1, "no map")
  end
end
