defmodule Koba.Repo.Migrations.AddCriteriaToWorkRuns do
  use Ecto.Migration

  def change do
    alter table(:work_runs) do
      # The criteria of the ticket at the start. A run from before K55 has none.
      add :criteria, {:array, :map}
      # What was open at the last step, with the reason of each one.
      add :left_open, {:array, :map}
      # The proof of each criterion, by its identifier.
      add :proofs, :map
      # When the ticket closed and Koba ended this run.
      add :ticket_closed_at, :utc_datetime
      # The last look at the folder of the run: "here", "gone", or "unknown".
      add :worktree, :text
      add :worktree_at, :utc_datetime_usec
    end

    # When the read started. A newer read of one ticket wins.
    alter table(:repository_reads) do
      add :started_at, :utc_datetime_usec
    end

    alter table(:cleanup_reads) do
      add :started_at, :utc_datetime_usec
    end
  end
end
