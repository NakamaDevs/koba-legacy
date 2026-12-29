defmodule Koba.Repo.Migrations.CreateSandboxComparisons do
  use Ecto.Migration

  # A comparison of solutions for one ticket, with the result of each trial. See `Koba.Sandbox.Comparisons`.
  # Only a new table: another Koba can work on this database during the migration.
  def change do
    create table(:sandbox_comparisons, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :repository, :text, null: false
      add :ticket, :text, null: false
      add :mode, :text, null: false
      add :engine, :text, null: false
      add :task, :text

      # The conditions, the candidates, and the results, as Koba made them. They must stay exactly the same
      # for a comparison after a restart.
      add :spec, :binary, null: false
      add :candidates, :binary, null: false
      add :rows, :binary
      # The revision of each candidate.
      add :sources, :map, null: false, default: %{}
      add :state, :text, null: false, default: "planned"
      add :message, :text
      add :selected, :text
      add :patch, :text
      # What stayed after the clean-up and why, and the bytes that a measured removal gave back.
      add :retained, {:array, :map}, null: false, default: []
      add :recovered_bytes, :bigint
      add :cleaned_at, :utc_datetime_usec
      add :started_at, :utc_datetime_usec, null: false
      add :changed_at, :utc_datetime_usec, null: false
      add :finished_at, :utc_datetime_usec
    end

    create index(:sandbox_comparisons, [:started_at])
  end
end
