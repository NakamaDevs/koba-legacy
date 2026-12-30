defmodule Koba.WorkspaceCarryTest do
  @moduledoc "A schedule, a run of a task and an old line of the queue carry the ID of the workspace (#122)."
  use Koba.DataCase, async: false

  alias Koba.{Repo, Tasks}
  alias Koba.Work.{Queue, QueueLine}
  alias Koba.Workspaces.Identity

  @task %{"id" => "daily", "name" => "Daily", "schedule" => %{"every" => "day", "at" => "09:00"}}

  defp id, do: Identity.id(Application.fetch_env!(:koba, :workspace))

  test "a run of a task has the ID of the workspace" do
    assert "ws-" <> _ = id()
    assert Tasks.open("daily", "schedule", ~U[2026-12-29 09:00:00Z]).workspace_id == id()
    assert Tasks.workspace_id(Map.put(@task, "repository", "example/repo")) == id()
  end

  test "a schedule has the ID, and an older schedule gets it without a new start time" do
    since = ~U[2026-12-01 09:00:00Z]

    assert %{workspace_id: nil} =
             Repo.insert!(%Tasks.Setting{
               task_id: "daily",
               since: since,
               schedule: @task["schedule"]
             })

    assert %{since: ^since} = setting = Tasks.setting(@task, ~U[2026-12-29 09:00:00Z])
    assert setting.workspace_id == id()
    assert Tasks.setting(Map.put(@task, "id", "new"), since).workspace_id == id()
  end

  test "the next write of an old line of the queue gives it the ID" do
    line =
      Repo.insert!(%QueueLine{
        repository: "example/repo",
        number: "7",
        title: "Old",
        position: 1,
        added_at: DateTime.utc_now()
      })

    assert line.workspace_id == nil
    assert Queue.due(line.id, "week") == :ok
    assert Repo.get!(QueueLine, line.id).workspace_id == id()
  end

  test "a line that has an ID keeps it" do
    line =
      Repo.insert!(%QueueLine{
        repository: "example/repo",
        number: "8",
        title: "New",
        position: 1,
        workspace_id: "ws-other",
        added_at: DateTime.utc_now()
      })

    assert Queue.due(line.id, "week") == :ok
    assert Repo.get!(QueueLine, line.id).workspace_id == "ws-other"
  end
end
