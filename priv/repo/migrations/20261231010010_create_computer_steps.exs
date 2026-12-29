defmodule Koba.Repo.Migrations.CreateComputerSteps do
  use Ecto.Migration

  # A step of a ticket that works on another computer. See `Koba.Computers.Steps`. Only a new table: another
  # Koba can work on this database during the migration.
  def change do
    create table(:computer_steps, primary_key: false) do
      add :id, :binary_id, primary_key: true
      # No reference: the history stays when the owner removes the computer.
      add :computer_id, :binary_id, null: false
      add :computer_name, :text, null: false
      add :repository, :text, null: false
      add :ticket, :text, null: false
      add :folder, :text, null: false
      add :branch, :text, null: false
      add :step, :text, null: false
      add :text, :text
      add :state, :text, null: false, default: "sent"
      add :reason, :text
      add :status, :integer
      add :summary, :text
      add :commit, :text
      add :action, :text
      add :lines, :text
      add :result, :text
      add :started_by, :text
      add :started_at, :utc_datetime_usec, null: false
      add :changed_at, :utc_datetime_usec, null: false
      add :finished_at, :utc_datetime_usec
    end

    create index(:computer_steps, [:computer_id, :started_at])
    # The server uses each identifier of a result one time.
    create unique_index(:computer_steps, [:result])

    # One ticket runs on one computer, connected or not.
    create unique_index(:computer_steps, ["lower(repository)", :ticket],
             where: "finished_at IS NULL",
             name: :computer_steps_active
           )
  end
end
