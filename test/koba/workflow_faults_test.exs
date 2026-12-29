defmodule Koba.WorkflowFaultsTest do
  use Koba.DataCase, async: false

  alias Koba.Workflow
  alias Koba.Workflow.Continuation
  alias Koba.WorkflowFaultWorker, as: Worker

  @now ~U[2030-01-01 10:00:00Z]
  @wake ~U[2030-01-01 11:00:00Z]

  setup do
    start_supervised!(Koba.Jido)
    start_supervised!({Worker, %{}})
    %{plan: plan(Ecto.UUID.generate())}
  end

  # Three branches of two steps, and one join.
  defp plan(number) do
    branches =
      for name <- ~w(a b c), {id, needs} <- [{name, []}, {name <> "-next", [name]}] do
        %{
          "id" => id,
          "kind" => "check",
          "repo" => "example/app",
          "needs" => needs,
          "criteria" => [id],
          "input" => "v1",
          "expect" => "v1"
        }
      end

    join = %{
      "id" => "join",
      "kind" => "join",
      "repo" => "example/app",
      "needs" => ~w(a-next b-next c-next),
      "criteria" => ["join"]
    }

    steps = branches ++ [join]

    %{
      Workflow.demo("example/app", number)
      | "steps" => steps,
        "acceptance" => Map.new(steps, &{&1["id"], "Check " <> &1["id"] <> "."}),
        "done" => Enum.map(steps, & &1["id"])
    }
    |> Map.put("workers", 4)
  end

  defp correct(plan, id) do
    steps =
      Enum.map(plan["steps"], fn step ->
        if step["id"] == id, do: %{step | "input" => "v2", "expect" => "v2"}, else: step
      end)

    %{plan | "steps" => steps, "revision" => plan["revision"] + 1}
  end

  defp step(snapshot, id), do: Enum.find(snapshot["steps"], &(&1["id"] == id))
  defp statuses(snapshot), do: Map.new(snapshot["steps"], &{&1["id"], &1["status"]})
  defp run(plan, now \\ @now), do: Workflow.run(plan, worker: Worker, now: now)

  defp restart do
    :ok = stop_supervised(Koba.Jido)
    start_supervised!(Koba.Jido)
  end

  defp stop_coordinator(work) do
    supervisor = start_supervised!(Task.Supervisor)
    task = Task.Supervisor.async_nolink(supervisor, work)
    assert_receive {:blocked, id}, 10_000
    Process.exit(task.pid, :kill)
    assert_receive {:DOWN, _, :process, _, :killed}
    restart()
    id
  end

  test "K65-AC14 three branches survive a failed check, a quota hold and a lost worker", %{
    plan: plan
  } do
    Worker.script("a", [{:failed, "The values differ."}, :passed])
    Worker.script("b", [{:hold, @wake}, :passed])
    Worker.script("c", [:lost_after])

    assert {:ok, first} = run(plan)

    assert statuses(first) == %{
             "a" => "failed",
             "a-next" => "blocked",
             "b" => "held",
             "b-next" => "waiting",
             "c" => "passed",
             "c-next" => "passed",
             "join" => "blocked"
           }

    assert %{"attempt" => 1, "reason" => "The values differ.", "wake_at" => nil} =
             step(first, "a")

    assert %{"attempt" => 1, "wake_at" => "2030-01-01T11:00:00Z", "reason" => reason} =
             step(first, "b")

    assert reason =~ "quota"
    assert first["wake_at"] == "2030-01-01T11:00:00Z"
    # The receipt settled the lost step. The worker did not run it again.
    assert Worker.calls("c") == 1
    assert length(Worker.state().lookups) == 1

    restart()
    assert {:ok, ^first} = run(plan)
    assert Worker.calls("b") == 1

    fixed = correct(plan, "a")
    assert {:ok, second} = run(fixed)
    assert %{"status" => "passed", "attempt" => 2, "evidence" => proof} = step(second, "a")
    assert proof["revision"] == 2
    assert step(second, "a-next")["status"] == "passed"
    assert step(second, "b")["status"] == "held"
    for id <- ~w(c c-next), do: assert(step(second, id) == step(first, id))
    assert {:error, :stale_revision} = run(plan)

    restart()
    assert {:ok, last} = run(fixed, @wake)
    assert last["status"] == "passed"
    assert last["wake_at"] == nil
    assert step(last, "b")["attempt"] == 1
    for id <- ~w(a a-next c c-next), do: assert(step(last, id) == step(second, id))

    %{calls: calls, effects: effects} = state = Worker.state()

    assert Enum.frequencies(calls) ==
             %{"a" => 2, "a-next" => 1, "b" => 2, "b-next" => 1, "c" => 1, "c-next" => 1}

    assert map_size(effects) == 7
    assert Enum.all?(effects, fn {_, count} -> count == 1 end)
    assert {:ok, ^last} = run(fixed, @wake)
    assert Worker.state() == state
  end

  test "a stopped coordinator reads the receipt and only then continues", %{plan: plan} do
    Worker.script("c", [{:block, self()}])
    assert "c" = stop_coordinator(fn -> run(plan) end)

    # The claim is still valid, so a second coordinator leaves it.
    assert {:ok, waiting} = run(plan)
    assert %{"status" => "running", "attempt" => 1, "wake_at" => deadline} = step(waiting, "c")
    assert is_binary(deadline)
    assert Worker.calls("c") == 1

    assert {:ok, %{"status" => "passed"}} = run(plan, @wake)
    assert Worker.calls("c") == 1
    assert Enum.all?(Worker.state().effects, fn {_, count} -> count == 1 end)
  end

  test "the original run wakes after a restart without a new request", %{plan: plan} do
    Worker.script("b", [{:hold, @wake}, :passed])
    assert {:ok, %{"status" => "held"}} = run(plan)
    restart()
    start_supervised!({Continuation, delay_ms: 0, workers: [Worker], clock: fn -> @now end})
    _ = :sys.get_state(Continuation)
    assert Worker.calls("b") == 1
    :ok = stop_supervised(Continuation)
    start_supervised!({Continuation, delay_ms: 0, workers: [Worker], clock: fn -> @wake end})
    _ = :sys.get_state(Continuation)
    assert {:ok, %{"status" => "passed"}} = Workflow.read(plan["id"])
    assert Worker.calls("b") == 2
  end

  test "a retry that loses its coordinator resumes from the original request", %{plan: plan} do
    Worker.script("a", [{:failed, "The values differ."}, {:block, self()}])
    assert {:ok, _} = run(plan)
    options = [worker: Worker, now: @now]
    stop_coordinator(fn -> Workflow.retry(plan["id"], 1, "a", 1, options) end)
    start_supervised!({Continuation, delay_ms: 0, workers: [Worker], clock: fn -> @wake end})
    _ = :sys.get_state(Continuation)
    # The index uses the real time of the request, so the test clock must be later.
    assert {:ok, %{"status" => "passed"} = snapshot} = Workflow.read(plan["id"])
    assert step(snapshot, "a")["attempt"] == 2
    assert Worker.calls("a") == 2
    assert Enum.all?(Worker.state().effects, fn {_, count} -> count == 1 end)
  end

  test "a worker that stops twice without a result ends as failed", %{plan: plan} do
    Worker.script("c", [:lost_before])
    assert {:ok, snapshot} = run(plan)
    assert %{"status" => "failed", "attempt" => 1, "reason" => reason} = step(snapshot, "c")
    assert reason == "The worker stopped twice without a result."
    assert step(snapshot, "b-next")["status"] == "passed"
    assert Worker.calls("c") == 2
    assert {:ok, ^snapshot} = run(plan)
    assert Worker.calls("c") == 2
  end

  test "repeated quota holds have a limit", %{plan: plan} do
    Worker.script("b", [{:hold, @now}])
    assert {:ok, snapshot} = run(plan)
    assert %{"status" => "failed", "reason" => reason} = step(snapshot, "b")
    assert reason == "The quota hold limit is reached."
    assert Worker.calls("b") == 4
  end

  test "an unavailable receipt store never starts the step again", %{plan: plan} do
    Worker.script("c", [:lost_after])
    Worker.script(:lookup, :unavailable)
    assert {:ok, first} = run(plan)
    assert %{"status" => "unknown", "wake_at" => "2030-01-01T10:00:30Z"} = step(first, "c")
    assert {:ok, _} = run(plan, ~U[2030-01-01 10:01:00Z])
    assert {:ok, last} = run(plan, ~U[2030-01-01 10:02:00Z])
    assert %{"status" => "unknown", "wake_at" => nil, "reason" => reason} = step(last, "c")
    assert reason =~ "by hand"
    assert {:ok, ^last} = run(plan, ~U[2030-01-01 10:03:00Z])
    assert Worker.calls("c") == 1
    assert length(Worker.state().lookups) == 3

    Worker.script(:lookup, :available)

    assert {:ok, %{"status" => "passed"}} =
             Workflow.reconcile(plan["id"], 1, "c", worker: Worker, now: @wake)

    assert Worker.calls("c") == 1
  end

  test "a retry of a failed worker step uses one new operation", %{plan: plan} do
    Worker.script("a", [{:failed, "The values differ."}])
    assert {:ok, _} = run(plan)
    options = [worker: Worker, now: @now]
    assert {:ok, retried} = Workflow.retry(plan["id"], 1, "a", 1, options)
    assert %{"status" => "failed", "attempt" => 2} = step(retried, "a")
    assert {:ok, ^retried} = Workflow.retry(plan["id"], 1, "a", 1, options)
    assert {:error, :retry_limit} = Workflow.retry(plan["id"], 1, "a", 2, options)
    assert Worker.calls("a") == 2
    # A plan with worker results cannot continue with the pure comparison.
    assert {:error, :worker_required} = Workflow.run(plan)
    assert {:error, :worker_required} = Workflow.retry(plan["id"], 1, "a", 2)
  end

  test "two coordinators claim each step once", %{plan: plan} do
    results =
      1..2 |> Task.async_stream(fn _ -> run(plan) end, timeout: 15_000) |> Enum.to_list()

    assert Enum.all?(results, &match?({:ok, {:ok, _}}, &1))
    assert {:ok, %{"status" => "passed"}} = run(plan)
    assert Enum.all?(Worker.state().effects, fn {_, count} -> count == 1 end)
    assert map_size(Worker.state().effects) == 6
  end
end
