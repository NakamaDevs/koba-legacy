defmodule Koba.Repo.Migrations.AddRevisionToOutboxWrites do
  use Ecto.Migration

  # The revision of an entry of the outbox (#141): 1 for the first request, and one more for each new request.
  def change do
    alter table(:outbox_writes) do
      add :revision, :integer, null: false, default: 1
    end
  end
end
