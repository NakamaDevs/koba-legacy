defmodule Koba.Repo.Migrations.CreateUnplacedReads do
  use Ecto.Migration

  # Only a new table. See docs/specs/k39-correct-ticket-states.md.
  def change do
    create table(:unplaced_reads) do
      add :read_at, :utc_datetime, null: false
      add :tickets, {:array, :map}, null: false
    end
  end
end
