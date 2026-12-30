defmodule Koba.Repo.Migrations.AddWorkspaceToWorkDecisions do
  use Ecto.Migration

  # An old decision keeps no workspace, so the column can be NULL.
  def change do
    alter table(:work_decisions) do
      add :workspace_id, :text
    end
  end
end
