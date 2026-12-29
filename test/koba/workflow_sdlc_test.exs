defmodule Koba.WorkflowSDLCTest do
  use Koba.DataCase, async: false

  alias Koba.{LocalJournal, Outbox, Workflow}

  setup do
    start_supervised!(Koba.Jido)
    number = System.system_time(:microsecond)
    %{number: number, id: Workflow.id("example/orbit", number)}
  end

  test "the local SDLC corrects a duplicate confirmation and keeps the independent result", %{
    number: number,
    id: id
  } do
    assert {:error, :not_found} = Workflow.status(id)
    assert {:ok, result} = Workflow.run_sdlc(number)
    assert result["status"] == "verified"
    assert result["source"] == "synthetic"
    assert result["workflow"]["id"] == id
    assert result["workflow"]["revision"] == 2
    assert result["checkout"]["status"] == "passed"
    assert result["checkout"]["profile"] == "koba"
    assert result["checkout"]["tree"]["NakamaDevs/koba"] =~ ~r/\A[0-9a-f]{40,64}\z/
    assert [%{"attempt" => 2}, %{"attempt" => 1}, %{"attempt" => 1}] = result["workflow"]["steps"]
    batches = Enum.filter(result["history"], &(&1["kind"] == "batch"))
    assert Enum.map(batches, & &1["steps"]) == [["upload", "guide"], ["upload"], ["join"]]
    [failure, corrected, _join] = batches
    assert failure["results"]["upload"]["outcome"] == "failed"
    assert failure["results"]["upload"]["actual"] == 3
    assert failure["results"]["upload"]["expected"] == 2
    assert corrected["results"]["upload"]["actual"] == 2
    assert failure["results"]["guide"] == Enum.at(result["workflow"]["steps"], 1)["evidence"]
    assert result["destination"]["receipt"]["writes"] == 1
    assert result["verification"]["digest"] == result["destination"]["receipt"]["digest"]
    assert result["verification"]["outcome"] == "passed"
    assert result["verification"]["source"] == "fixture"
    assert {:ok, ^result} = Workflow.status(id)
    assert {:ok, ^result} = Workflow.run_sdlc(number)
  end

  test "a stop after a lost reply recovers the receipt before the first post check", %{
    id: id,
    number: number
  } do
    caller = self()
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        [:koba, :workflow, :lost_reply],
        fn _, _, _, owner ->
          send(owner, {:lost_reply, self()})
          receive do: (:continue -> :ok)
        end,
        caller
      )

    on_exit(fn -> :telemetry.detach(handler) end)
    supervisor = start_supervised!(Task.Supervisor)
    task = Task.Supervisor.async_nolink(supervisor, fn -> Workflow.run_sdlc(number) end)
    assert_receive {:lost_reply, pid}
    assert pid == task.pid
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ref, :process, ^pid, :killed}
    assert ref == task.ref
    :ok = :telemetry.detach(handler)
    :ok = stop_supervised(Koba.Jido)
    start_supervised!(Koba.Jido)
    assert {:ok, interrupted} = Workflow.status(id)
    assert interrupted["status"] == "unknown"
    assert interrupted["verification"] == nil
    assert {:ok, [unconfirmed]} = Outbox.read(id)
    assert unconfirmed["attempt"] == 1
    assert {:ok, receipt} = Outbox.receipt(unconfirmed["id"])
    assert {:ok, result} = Workflow.run_sdlc(number)
    assert result["status"] == "verified"
    assert result["destination"]["receipt"] == receipt
    assert result["destination"]["attempt"] == 1
    assert result["history"] == interrupted["history"]
    assert {:ok, ^result} = Workflow.run_sdlc(number)
  end

  test "a JSON plan cannot launch the profile or replace the saved workflow", %{
    id: id,
    number: number
  } do
    plan = Workflow.demo("example/orbit", number)
    assert {:error, :invalid_plan} = Workflow.run(Map.put(plan, "profile", "sdlc"))
    assert {:error, :not_found} = Workflow.status(id)
    assert {:ok, _} = Workflow.run_sdlc(number)
    assert {:error, :revision_conflict} = Workflow.start(%{plan | "revision" => 3})
    assert {:ok, %{"status" => "verified"}} = Workflow.status(id)
  end

  test "the ordinary ticket path reads the plan without starting a delivery", %{number: number} do
    plan = Workflow.demo("example/app", number)
    assert {:ok, _} = Workflow.start(plan)
    assert {:ok, current} = Workflow.status(plan["id"])
    assert current["status"] == "ready"
    assert current["verification"] == nil
    assert current["destination"] == nil
    assert {:ok, [_]} = Workflow.history(plan["id"])
  end

  test "a changed artifact or mismatched verification cannot certify a previous receipt", %{
    id: id,
    number: number
  } do
    assert {:ok, _} = Workflow.run_sdlc(number)

    assert {:ok, _} =
             LocalJournal.update(:pilot, id, fn data ->
               {:ok, put_in(data, ["artifact", "version"], "original")}
             end)

    assert {:ok, %{"status" => "unknown"}} = Workflow.status(id)
    assert {:error, :conflict} = Workflow.run_sdlc(number)

    assert {:ok, _} =
             LocalJournal.update(:pilot, id, fn data ->
               data = put_in(data, ["artifact", "version"], "corrected")
               {:ok, put_in(data, ["verification", "actual"], 3)}
             end)

    assert {:ok, %{"status" => "unknown"}} = Workflow.status(id)
    assert {:error, :receipt_mismatch} = Workflow.run_sdlc(number)
  end

  test "a saved Koba check links to the selected ticket and only changes refresh work", %{
    number: number
  } do
    :ok = Koba.Work.subscribe()
    assert {:ok, ticket} = Workflow.check(:koba, number)
    assert ticket["id"] == Workflow.id("NakamaDevs/koba", number)
    assert {:ok, result} = Workflow.status(ticket["id"])
    assert result["source"] == "local"
    assert result["status"] == "passed"
    assert result["workflow"] == ticket
    assert result["destination"] == nil
    assert Enum.all?(result["history"], fn _ -> assert_receive :work_changed end)
    assert {:ok, ^ticket} = Workflow.check(:koba, number)
    refute_received :work_changed
    assert {:error, :unknown_profile} = Workflow.check(:koba, "example/orbit")
  end
end
