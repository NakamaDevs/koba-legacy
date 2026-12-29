defmodule Koba.Computers.RecoveryRecordTest do
  @moduledoc "The saved record of a synthetic recovery. See `docs/specs/k78-node-recovery.md`."
  use Koba.DataCase, async: false

  import Koba.ServerFixture, only: [server!: 0]
  alias Koba.Computers.{Computer, Recovery}
  alias Koba.LocalJournal

  @now ~U[2026-12-29 10:00:00Z]

  setup do
    start_supervised!(Koba.Jido)
    %{computer: %Computer{id: Ecto.UUID.generate(), state: nil}}
  end

  defp evidence(computer, runs) do
    failed = {computer.id, @now, {:failed, :service}}

    %{
      route: {computer.id, @now, :reachable},
      health: failed,
      supervisor: failed,
      runs: {computer.id, @now, runs}
    }
  end

  defp record(computer, key, options \\ []) do
    evidence = evidence(computer, options[:runs] || :idle)
    policy = options[:policy] || %{service: true}
    Recovery.record(key, computer, [], @now, evidence, policy, options[:fixture] || :retry)
  end

  defp restart do
    :ok = stop_supervised(Koba.Jido)
    start_supervised!(Koba.Jido)
  end

  test "K78-AC9 the record is there after a restart, and a repeat makes no attempt", %{
    computer: computer
  } do
    assert Recovery.history(computer.id) == {:ok, []}
    assert {:ok, saved} = record(computer, "one")

    assert %{
             "id" => "one",
             "at" => "2026-12-29T10:00:00Z",
             "state" => "finished",
             "report" => %{"action" => "service", "attempts" => 2, "result" => "recovered"}
           } = saved

    restart()
    assert Recovery.history(computer.id) == {:ok, [saved]}
    # The first result stays, also with other values.
    assert record(computer, "one", fixture: :failure) == {:ok, saved}
    assert Recovery.history(computer.id) == {:ok, [saved]}
    assert Recovery.history(Ecto.UUID.generate()) == {:ok, []}
  end

  test "K78-AC9 a refusal is also in the record", %{computer: computer} do
    assert {:ok, %{"report" => denied}} = record(computer, "one", policy: %{service: false})
    assert %{"result" => "policy_denied", "attempts" => 0, "action" => "none"} = denied
    assert {:ok, %{"report" => active}} = record(computer, "two", runs: :active)
    assert %{"result" => "active_run", "attempts" => 0} = active
    assert {:ok, [%{"id" => "one"}, %{"id" => "two"}]} = Recovery.history(computer.id)
  end

  test "K78-AC10 a stop during an attempt stays unresolved and stops the next one", %{
    computer: computer
  } do
    started = %{
      "id" => "one",
      "at" => "2026-12-29T10:00:00Z",
      "state" => "started",
      "report" => nil
    }

    {:ok, _} =
      LocalJournal.update(:recovery, computer.id, fn _ -> {:ok, %{"records" => [started]}} end)

    restart()
    assert {:error, :unresolved} = record(computer, "one")
    assert {:error, :unresolved} = record(computer, "two")
    assert Recovery.history(computer.id) == {:ok, [started]}
  end

  test "K78-AC9 the record has a limit, and a server and a wrong key make none", %{
    computer: computer
  } do
    for key <- [nil, "", "a b", String.duplicate("a", 65)],
        do: assert({:error, :invalid} = record(computer, key))

    full =
      for n <- 1..100, do: %{"id" => "r#{n}", "at" => "", "state" => "finished", "report" => %{}}

    {:ok, _} =
      LocalJournal.update(:recovery, computer.id, fn _ -> {:ok, %{"records" => full}} end)

    assert {:error, :limit} = record(computer, "one")
    server!()
    assert {:error, :server_mode} = record(%{computer | id: Ecto.UUID.generate()}, "one")
  end
end
