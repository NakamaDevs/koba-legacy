defmodule Koba.Repo.Migrations.AddEngineToWorkRuns do
  use Ecto.Migration

  # Only new columns with a default, so the present runs keep their runner.
  # See docs/specs/k48-durable-steps.md.
  def change do
    alter table(:work_runs) do
      add :engine, :string, null: false, default: "runner"
      add :turn, :integer, null: false, default: 0
      add :turn_step, :integer
      add :wakes, :integer, null: false, default: 0
    end

    alter table(:work_attempts) do
      add :turn, :integer, null: false, default: 0
    end
  end
end
