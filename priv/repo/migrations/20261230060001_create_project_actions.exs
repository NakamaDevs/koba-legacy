defmodule Koba.Repo.Migrations.CreateProjectActions do
  use Ecto.Migration

  # Each action that sets up a part of a project, with a fixed key. See issue 94.
  def change do
    create table(:project_actions) do
      add :key, :text, null: false
      add :kind, :text, null: false
      add :repository, :text, null: false
      add :name, :text, null: false
      # "writes", "done", "failed", or "unsure"
      add :state, :text, null: false
      add :input, :map, null: false, default: %{}
      add :result, :map, null: false, default: %{}
      add :error, :text
      add :started_at, :utc_datetime, null: false
      add :finished_at, :utc_datetime
    end

    create unique_index(:project_actions, [:key])
  end
end
