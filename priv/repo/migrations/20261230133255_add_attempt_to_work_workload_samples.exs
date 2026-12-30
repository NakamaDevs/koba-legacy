defmodule Koba.Repo.Migrations.AddAttemptToWorkWorkloadSamples do
  use Ecto.Migration

  # The attempt that a sample measured (#145). An older sample has none, so its attempt stays "not known".
  def change do
    alter table(:work_workload_samples) do
      add :attempt_id, :binary_id
    end

    create index(:work_workload_samples, [:attempt_id])
  end
end
