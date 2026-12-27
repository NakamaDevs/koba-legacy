defmodule Koba.Repo.Migrations.CreateComputers do
  use Ecto.Migration

  # Only new tables: another Koba can work on this database during the migration.
  def change do
    create table(:computers, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :text, null: false
      add :key_hash, :text, null: false
      add :last_seen_at, :utc_datetime_usec
    end

    create unique_index(:computers, ["lower(name)"], name: :computers_name_index)
    create unique_index(:computers, [:key_hash])

    create table(:computer_states, primary_key: false) do
      add :computer_id, references(:computers, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :version, :text, null: false
      add :rex, :text, null: false
      add :clones, {:array, :map}, null: false, default: []
      add :read_at, :utc_datetime_usec, null: false
    end

    # The present code has the identifier 1, so there is never a second one.
    create table(:computer_codes) do
      add :name, :text, null: false
      add :code_hash, :text, null: false
      add :expires_at, :utc_datetime_usec, null: false
    end
  end
end
