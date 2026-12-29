defmodule Koba.Repo.Migrations.AddPlacesForHeavySteps do
  use Ecto.Migration

  def change do
    alter table(:work_runs) do
      # Since when the next step waits for a place, and the step that the owner selected.
      add :queued_at, :utc_datetime_usec
      add :queued_step, :integer
    end

    alter table(:work_settings) do
      add :heavy_steps, :integer, null: false, default: 2
      # Without a value, it follows the cores of the computer.
      add :load_limit, :integer
    end
  end
end
