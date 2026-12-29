defmodule Koba.Workflow.ContinuationTest do
  use Koba.DataCase, async: false

  alias Koba.{Outbox, Workflow}
  alias Koba.Delivery.Targets
  alias Koba.Workflow.Continuation

  setup do
    start_supervised!(Koba.Jido)
    start_supervised!({Task.Supervisor, name: Task.Supervisor})
    :ok = Koba.Work.subscribe()
    %{number: System.system_time(:microsecond)}
  end

  defp stop_during(event, work) do
    owner = self()
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        [:koba, :workflow, event],
        fn _, _, _, test ->
          send(test, {:stop, self()})
          receive do: (:continue -> :ok)
        end,
        owner
      )

    on_exit(fn -> :telemetry.detach(handler) end)
    task = Task.Supervisor.async_nolink(Task.Supervisor, work)
    assert_receive {:stop, pid}, 10_000
    assert pid == task.pid
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ref, :process, ^pid, :killed}
    assert ref == task.ref
    :ok = :telemetry.detach(handler)
  end

  defp restart do
    stop_supervised!(Koba.Jido)
    start_supervised!(Koba.Jido)
    start_supervised!({Continuation, delay_ms: 0})
    assert_receive {:resumed, _}, 10_000
  end

  defp watch do
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        [:koba, :workflow, :resumed],
        fn _, _, details, owner ->
          send(owner, {:resumed, details})
        end,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  test "K74-AC7 only interrupted runs resume, with a fresh check of the original revision", %{
    number: number
  } do
    first = Workflow.demo("example/api", number)
    second = Workflow.demo("example/web", number)
    preview = Workflow.demo("example/docs", number)
    assert {:ok, _} = Workflow.start(preview)
    stop_during(:checked, fn -> Workflow.run(first) end)
    stop_during(:checked, fn -> Workflow.run(second) end)
    assert {:ok, _} = Workflow.start(%{second | "revision" => 2})
    watch()
    restart()
    assert {:ok, %{"status" => "passed"}} = Workflow.read(first["id"])
    assert {:ok, %{"status" => "ready", "revision" => 2}} = Workflow.read(second["id"])
    assert {:ok, %{"status" => "ready"}} = Workflow.read(preview["id"])
    assert {:ok, [_, _, _]} = Workflow.history(first["id"])
  end

  test "K69-AC11 a lost reply resumes once, with independent target evidence", %{number: number} do
    id = Workflow.id("example/orbit", number)
    stop_during(:lost_reply, fn -> Workflow.run_sdlc(number) end)
    assert {:ok, [%{"state" => "unknown"} = entry]} = Outbox.read(id)
    assert {:ok, receipt} = Outbox.receipt(entry["id"])
    watch()
    restart()
    assert {:ok, %{"status" => "verified", "targets" => report}} = Workflow.status(id)
    assert report["source"] == "synthetic"
    assert report["status"] == "incomplete"
    assert {:ok, ^report} = Targets.read("example/orbit", number)
    assert Enum.map(report["destinations"], & &1["id"]) == ["fixture", "archive"]
    assert Enum.all?(report["destinations"], &(&1["attempt"] == 1))
    assert {:ok, [first, second]} = Outbox.read(id)
    assert first["receipt"] == receipt
    assert first["attempt"] == 1
    assert second["receipt"]["writes"] == 1
    assert {:ok, _} = Workflow.run_sdlc(number)
    assert {:ok, [^first, ^second]} = Outbox.read(id)
  end

  test "a stop during the second destination keeps the first target's receipt", %{number: number} do
    id = Workflow.id("example/orbit", number)
    stop_during(:archive_reply, fn -> Workflow.run_sdlc(number) end)

    assert {:ok, [%{"state" => "delivered"} = first, %{"state" => "unknown"} = pending]} =
             Outbox.read(id)

    assert {:ok, %{"status" => "unknown", "targets" => report}} = Workflow.status(id)
    assert Enum.map(report["destinations"], & &1["status"]) == ["available", "pending"]
    watch()
    restart()
    assert {:ok, [^first, %{"state" => "delivered", "attempt" => 1} = second]} = Outbox.read(id)
    assert second["id"] == pending["id"]
    assert {:ok, %{"status" => "verified"}} = Workflow.status(id)
  end

  test "a lost reply at an isolated bare Git origin is checked before replay" do
    revision = String.duplicate("a", 40)
    workspace = Ecto.UUID.generate()

    policy = %{
      "workspace" => workspace,
      "repositories" => %{
        "example/orbit" => %{
          "revision" => revision,
          "actions" => ["git"],
          "protected" => ["main"]
        }
      }
    }

    intent = %{
      "workspace" => workspace,
      "repository" => "example/orbit",
      "revision" => revision,
      "ticket" => "42",
      "action" => "git",
      "target" => "fixture",
      "digest" => String.duplicate("b", 64)
    }

    assert {:ok, entry} = Outbox.enqueue(intent, policy)
    key = entry["id"]
    origin = Koba.Outbox.GitFixture.create(key)

    assert {:ok, %{"state" => "unknown"} = lost} =
             Outbox.reconcile(policy, key, :lost_after, Koba.Outbox.GitFixture)

    File.rename!(origin, origin <> ".offline")
    assert {:ok, ^lost} = Outbox.reconcile(policy, key, :ok, Koba.Outbox.GitFixture)
    stop_supervised!(Koba.Jido)
    start_supervised!(Koba.Jido)
    File.rename!(origin <> ".offline", origin)

    assert {:ok, %{"state" => "delivered", "attempt" => 1} = delivered} =
             Outbox.reconcile(policy, key, :ok, Koba.Outbox.GitFixture)

    assert {:ok, ^delivered} = Outbox.reconcile(policy, key, :ok, Koba.Outbox.GitFixture)

    assert [_] =
             File.read!(Path.join(origin, "logs/refs/koba/" <> key))
             |> String.split("\n", trim: true)
  end
end
