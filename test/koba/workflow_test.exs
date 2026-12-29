defmodule Koba.WorkflowTest do
  use Koba.DataCase, async: false

  alias Koba.Workflow

  setup do
    start_supervised!(Koba.Jido)
    %{plan: Workflow.demo("example/app", Ecto.UUID.generate())}
  end

  defp step(snapshot, id), do: Enum.find(snapshot["steps"], &(&1["id"] == id))

  defp change(plan, id, key, value) do
    update_in(plan["steps"], fn steps ->
      Enum.map(steps, fn step ->
        if step["id"] == id, do: Map.put(step, key, value), else: step
      end)
    end)
  end

  test "K65-AC1 a single check needs no triage and preview saves nothing", %{plan: plan} do
    short = %{
      plan
      | "steps" => [hd(plan["steps"])],
        "acceptance" => %{"api" => "Check the API."},
        "done" => ["api"]
    }

    assert {:ok, snapshot} = Workflow.preview(short)
    assert [%{"status" => "ready", "id" => "api"}] = snapshot["steps"]
    assert {:error, :not_found} = Workflow.read("example/app", plan["issue"]["number"])
    assert {:ok, %{"status" => "passed"}} = Workflow.run(short)
  end

  test "K65-AC2 invalid dependencies and incomplete criteria save nothing", %{plan: plan} do
    for bad <- [
          %{plan | "steps" => plan["steps"] ++ [hd(plan["steps"])]},
          change(plan, "api", "needs", ["missing"]),
          change(plan, "api", "needs", ["join"]),
          change(plan, "api", "needs", ["api"]),
          change(plan, "join", "needs", ["api", "api"]),
          change(plan, "web", "criteria", []),
          %{plan | "scope" => ""},
          %{plan | "done" => ["missing"]},
          %{plan | "steps" => [nil]}
        ] do
      assert {:error, _} = Workflow.run(bad)
      assert {:error, :not_found} = Workflow.read(plan["id"])
    end
  end

  test "K65-AC3 independent work finishes and a failed input blocks its join", %{plan: plan} do
    bad = change(plan, "api", "input", "wrong")
    assert {:ok, snapshot} = Workflow.run(bad)
    assert step(snapshot, "api")["status"] == "failed"
    assert step(snapshot, "web")["status"] == "passed"
    assert step(snapshot, "join")["status"] == "blocked"
    assert step(snapshot, "join")["attempt"] == 0

    assert {:ok, [_, %{"kind" => "batch", "steps" => ["api", "web"]}]} =
             Workflow.history(plan["id"])
  end

  test "K65-AC4 resume after a restart and repeat the same plan", %{plan: plan} do
    assert {:ok, _} = Workflow.start(plan)
    assert {:ok, before} = Workflow.advance(plan["id"], 1)
    assert step(before, "join")["status"] == "ready"
    :ok = stop_supervised(Koba.Jido)
    start_supervised!(Koba.Jido)
    assert {:ok, ^before} = Workflow.read("example/app", plan["issue"]["number"])
    assert {:ok, finished} = Workflow.run(plan)
    assert finished["status"] == "passed"
    assert {:ok, ^finished} = Workflow.run(plan)
    assert {:ok, [_, _, _]} = Workflow.history(plan["id"])
    assert Enum.all?(finished["steps"], &(&1["attempt"] == 1))
  end

  test "K65-AC4 a stop during one branch preserves the earlier batch", %{plan: plan} do
    plan = Map.put(plan, "workers", 1)
    assert {:ok, _} = Workflow.start(plan)
    assert {:ok, first} = Workflow.advance(plan["id"], 1)
    assert step(first, "api")["status"] == "passed"
    assert step(first, "web")["status"] == "ready"

    caller = self()
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        [:koba, :workflow, :checked],
        fn _, _, _, owner ->
          send(owner, {:checked, self()})

          receive do
            :continue -> :ok
          end
        end,
        caller
      )

    on_exit(fn -> :telemetry.detach(handler) end)
    supervisor = start_supervised!(Task.Supervisor)
    task = Task.Supervisor.async_nolink(supervisor, fn -> Workflow.advance(plan["id"], 1) end)
    assert_receive {:checked, pid}
    assert pid == task.pid
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ref, :process, ^pid, :killed}
    assert ref == task.ref
    :ok = :telemetry.detach(handler)
    :ok = stop_supervised(Koba.Jido)
    start_supervised!(Koba.Jido)
    assert {:ok, ^first} = Workflow.read(plan["id"])
    assert {:ok, finished} = Workflow.run(plan)
    assert finished["status"] == "passed"
    assert Enum.all?(finished["steps"], &(&1["attempt"] == 1))
  end

  test "K65-AC4 simultaneous requests commit one copy of each decision", %{plan: plan} do
    results =
      1..2 |> Task.async_stream(fn _ -> Workflow.run(plan) end, timeout: 15_000) |> Enum.to_list()

    assert Enum.all?(results, &match?({:ok, {:ok, %{"status" => "passed"}}}, &1))
    assert {:ok, [_, _, _]} = Workflow.history(plan["id"])
  end

  test "K65-AC5 a corrected input keeps unrelated evidence and invalidates its join", %{
    plan: plan
  } do
    assert {:ok, first} = Workflow.run(plan)
    changed = change(%{plan | "revision" => 2}, "api", "input", "wrong")
    assert {:ok, second} = Workflow.run(changed)
    assert step(second, "web") == step(first, "web")
    assert step(second, "join")["evidence"] == nil
    assert step(second, "join")["status"] == "blocked"
    assert {:error, :stale_revision} = Workflow.run(plan)
    assert {:error, :revision_conflict} = Workflow.run(%{plan | "revision" => 2})
    assert {:ok, third} = Workflow.run(%{plan | "revision" => 3})
    assert step(third, "web") == step(first, "web")
    assert step(third, "api")["attempt"] == 3
    assert step(third, "join")["attempt"] == 2
    assert third["status"] == "passed"

    assert {:ok, fourth} =
             Workflow.run(%{plan | "revision" => 4, "scope" => "Check a new scope."})

    assert step(fourth, "web")["attempt"] == 2
  end

  test "K65-AC5 the ticket, the tree and an open question refine one branch", %{plan: plan} do
    assert plan["issue"]["repo"] == "example/app"
    assert plan["id"] == Workflow.id("example/app", plan["issue"]["number"])
    assert {:ok, baseline} = Workflow.run(plan)
    changed = %{plan | "revision" => 2, "questions" => %{"api" => "Which version is required?"}}
    assert {:ok, waiting} = Workflow.run(changed)
    assert step(waiting, "api")["status"] == "held"
    assert step(waiting, "web") == step(baseline, "web")
    assert step(waiting, "join")["evidence"] == nil
    updated = %{plan | "revision" => 3, "tree" => %{"example/app" => "tree-v2"}}
    assert {:ok, current} = Workflow.run(updated)
    assert step(current, "web")["attempt"] == 2
    assert step(current, "web")["evidence"]["source"] == "tree-v2"
    assert {:error, :invalid_plan} = Workflow.preview(%{plan | "tree" => %{}})

    assert {:error, :invalid_plan} =
             Workflow.preview(%{plan | "issue" => %{plan["issue"] | "number" => 2}})
  end

  test "K65-AC6 a retry uses the failed attempt once and stops on the same cause", %{plan: plan} do
    bad = change(plan, "api", "input", "wrong")
    assert {:ok, _} = Workflow.run(bad)
    assert {:ok, retried} = Workflow.retry(plan["id"], 1, "api", 1)
    assert step(retried, "api")["attempt"] == 2
    assert {:ok, ^retried} = Workflow.retry(plan["id"], 1, "api", 1)
    assert {:error, :retry_limit} = Workflow.retry(plan["id"], 1, "api", 2)
    assert {:error, :not_failed} = Workflow.retry(plan["id"], 1, "web", 1)
  end

  test "K65-AC7 a hold leaves independent work available and targets have explicit gates", %{
    plan: plan
  } do
    targets = %{"example/app" => "release", "example/site" => "deploy"}
    tree = Map.put(plan["tree"], "example/site", "site-v1")
    plan = change(%{plan | "targets" => targets, "tree" => tree}, "web", "repo", "example/site")
    held = Map.put(plan, "holds", %{"steps" => ["api"]})
    assert {:ok, snapshot} = Workflow.run(held)
    assert step(snapshot, "api")["status"] == "held"
    assert step(snapshot, "web")["status"] == "passed"
    assert {:ok, ready} = Workflow.run(%{plan | "revision" => 2})
    assert ready["status"] == "held"

    assert for(gate <- ready["steps"], gate["kind"] == "gate", do: gate["action"]) ==
             ~w(release release deploy acceptance)

    assert Enum.all?(ready["steps"], &(&1["kind"] != "gate" or &1["attempt"] == 0))
  end

  test "K65-AC8 evidence identifies the operation and the exact attempt", %{plan: plan} do
    assert {:ok, snapshot} = Workflow.run(plan)

    assert %{
             "revision" => 1,
             "environment" => "synthetic",
             "attempt" => 1,
             "command" => "compare",
             "outcome" => "passed",
             "digest" => digest
           } =
             step(snapshot, "api")["evidence"]

    assert digest =~ ~r/\A[0-9a-f]{64}\z/

    assert step(snapshot, "join")["evidence"]["inputs"] == %{
             "api" => digest,
             "web" => step(snapshot, "web")["evidence"]["digest"]
           }
  end

  test "K65-AC9 a worker limit bounds each batch and rejects unsupported operations", %{
    plan: plan
  } do
    assert {:error, _} = Workflow.run(change(plan, "web", "kind", "push"))
    assert {:error, _} = Workflow.run(Map.put(plan, "workers", 100))
    assert {:ok, _} = Workflow.run(Map.put(plan, "workers", 1))
    assert {:ok, [_, first, second, last]} = Workflow.history(plan["id"])
    assert [first["steps"], second["steps"], last["steps"]] == [["api"], ["web"], ["join"]]
  end
end
