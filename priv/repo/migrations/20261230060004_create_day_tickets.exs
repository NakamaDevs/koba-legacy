defmodule Koba.Repo.Migrations.CreateDayTickets do
  use Ecto.Migration

  # A comment about a finished ticket that became a draft of a new ticket. The key stops a second one.
  # See issue 82.
  def change do
    create table(:day_tickets) do
      add :key, :text, null: false
      add :repository, :text, null: false
      add :number, :text, null: false
      add :comment, :text, null: false
      add :plan_id, references(:plans, on_delete: :nilify_all)
      add :created_at, :utc_datetime, null: false
    end

    create unique_index(:day_tickets, [:key])
  end
end
