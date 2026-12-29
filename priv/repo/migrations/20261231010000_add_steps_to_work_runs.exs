defmodule Koba.Repo.Migrations.AddStepsToWorkRuns do
  use Ecto.Migration

  # The list of the steps that a run had at its start. See `Koba.Work.StepsList`. A run from before K40 has
  # none, and it shows the 20 steps of Koba.
  def change do
    alter table(:work_runs) do
      add :steps, :map
    end
  end
end
