defmodule Koba.Repo.Migrations.CreateServiceMarks do
  use Ecto.Migration

  def change do
    # One row for each start of Koba. See `Koba.Service`.
    create table(:service_marks) do
      add :version, :text, null: false
      add :started_at, :utc_datetime, null: false
      # The last sign of life. Without `stopped_at`, Koba ended at about this time.
      add :alive_at, :utc_datetime, null: false
      add :stopped_at, :utc_datetime
      # The seconds without service before this start, or nil for the first start.
      add :down_seconds, :integer
      # The work of the start: its milliseconds, the runs that it took again, and its time.
      add :reconcile_ms, :integer
      add :reconciled_runs, :integer
      add :reconciled_at, :utc_datetime
    end
  end
end
