defmodule Koba.Repo.Migrations.CreateTicketReadsAndMessages do
  use Ecto.Migration

  def change do
    # The last read of one ticket. The columns of the last good read stay after a failed one.
    create table(:ticket_reads) do
      # In lower case, because GitHub does not see a difference.
      add :repository, :text, null: false
      add :number, :text, null: false
      add :tried_at, :utc_datetime_usec, null: false
      # Why the last read failed.
      add :problem, :text
      # When the last good read started. The newer read wins.
      add :started_at, :utc_datetime_usec
      add :ticket, :map
      add :closed_at, :utc_datetime
    end

    create unique_index(:ticket_reads, [:repository, :number])

    # The words of the owner to an agent.
    create table(:work_messages) do
      add :run_id, references(:work_runs, type: :binary_id, on_delete: :delete_all), null: false
      add :text, :text, null: false
      add :step, :integer
      # "saved", "got", or "failed"
      add :state, :text, null: false, default: "saved"
      add :problem, :text
      add :saved_at, :utc_datetime_usec, null: false
      add :got_at, :utc_datetime_usec
    end

    create index(:work_messages, [:run_id])
  end
end
