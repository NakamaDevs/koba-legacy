defmodule Koba.Repo.Migrations.CreateFieldFills do
  use Ecto.Migration

  # Only new tables: the runs that fill in the missing type and assignee of issues, and each change (#49).
  def change do
    create table(:field_fill_runs) do
      add :repository, :text, null: false
      # "preview" (nothing written), "done", "back", or "failed"
      add :state, :text, null: false, default: "preview"
      add :dry, :boolean, null: false, default: true
      add :by_itself, :boolean, null: false, default: false
      add :error, :text
      add :started_at, :utc_datetime, null: false
      add :accepted_at, :utc_datetime
      add :back_at, :utc_datetime
    end

    create index(:field_fill_runs, [:repository])

    create table(:field_fill_changes) do
      add :run_id, references(:field_fill_runs, on_delete: :delete_all), null: false
      add :repository, :text, null: false
      add :item, :text, null: false
      add :number, :integer, null: false
      add :title, :text
      add :url, :text
      add :field, :text, null: false
      add :value, :text
      add :value_id, :text
      add :sure, :boolean, null: false, default: false
      add :reason, :text
      # "proposed", "left_out", "question", "changed", "failed", or "back"
      add :state, :text, null: false, default: "proposed"
      add :note, :text
    end

    create index(:field_fill_changes, [:run_id])
    create index(:field_fill_changes, [:repository, :number, :field])
  end
end
