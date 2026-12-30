defmodule Koba.Repo.Migrations.AddWorkspaceToTasks do
  use Ecto.Migration

  # An old schedule and an old run keep no workspace, so the column can be NULL (#122).
  def change do
    alter table(:task_settings) do
      add :workspace_id, :text
    end

    alter table(:task_runs) do
      add :workspace_id, :text
    end
  end
end
