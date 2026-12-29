defmodule Koba.Repo.Migrations.CreateReadFailures do
  use Ecto.Migration

  # Only a new table. See docs/specs/k47-current-cycle-first.md.
  def change do
    create table(:read_failures, primary_key: false) do
      add :repository, :string, primary_key: true
      add :failed_at, :utc_datetime, null: false
    end
  end
end
