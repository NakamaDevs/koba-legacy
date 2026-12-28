defmodule Koba.Repo.Migrations.CreateSignIns do
  use Ecto.Migration

  # Only new tables. See docs/specs/k36-sign-in-to-the-server.md.
  def change do
    create table(:sign_in_sessions) do
      add :id_hash, :text, null: false
      add :settings_hash, :text, null: false
      add :ends_at, :utc_datetime_usec, null: false
    end

    create unique_index(:sign_in_sessions, [:id_hash])

    create table(:sign_ins) do
      add :start_hash, :text, null: false
      add :result, :text, null: false
      add :at, :utc_datetime_usec, null: false
    end

    create unique_index(:sign_ins, [:start_hash])
  end
end
