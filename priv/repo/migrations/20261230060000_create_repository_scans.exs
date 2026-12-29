defmodule Koba.Repo.Migrations.CreateRepositoryScans do
  use Ecto.Migration

  # Only new tables. What Koba reads in the files of each repository, for the pages Projects, Dependencies,
  # and Security. See issues 93, 46, 89, and 51.
  def change do
    create table(:repository_scans, primary_key: false) do
      add :repository, :text, primary_key: true
      add :commit, :text
      add :committed_at, :text
      add :error, :text
      # The files that each item of the setup list found, by the ID of the item.
      add :setup, :map, null: false, default: %{}
      add :dependencies, {:array, :map}, null: false, default: []
      add :locks, {:array, :map}, null: false, default: []
      add :packages, {:array, :map}, null: false, default: []
      add :telemetry, {:array, :map}, null: false, default: []
      add :read_at, :utc_datetime, null: false
    end

    # One value for each setting of the owner that has no other place.
    create table(:options, primary_key: false) do
      add :key, :text, primary_key: true
      add :value, :map, null: false, default: %{}
      add :changed_at, :utc_datetime, null: false
    end
  end
end
