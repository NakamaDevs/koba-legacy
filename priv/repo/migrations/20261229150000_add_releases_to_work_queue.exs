defmodule Koba.Repo.Migrations.AddReleasesToWorkQueue do
  use Ecto.Migration

  def change do
    alter table(:work_queue) do
      # "ticket" or "release"
      add :kind, :text, null: false, default: "ticket"
    end

    create table(:work_releases, primary_key: false) do
      # Also `run_id` of its line, after the start.
      add :id, :binary_id, primary_key: true
      # Not a reference: the line of a task that waits can go away.
      add :line_id, :bigint, null: false
      add :repository, :text, null: false
      add :state, :text, null: false, default: "waits"
      add :automatic, :boolean, null: false, default: false
      # If it keeps the lock of its repository.
      add :holds, :boolean, null: false, default: false
      add :base, :text
      add :commit, :text
      add :version, :text
      add :notes, :text
      add :commands, :map, null: false, default: %{}
      add :parts, :map, null: false, default: %{}
      add :failed_commit, :text
      add :starts, :integer, null: false, default: 0
      add :session, :text
      add :message, :text
      add :queued_at, :utc_datetime_usec
      add :added_at, :utc_datetime_usec, null: false
      add :started_at, :utc_datetime_usec
      add :finished_at, :utc_datetime_usec
    end

    create index(:work_releases, ["lower(repository)", :added_at])
    create index(:work_releases, [:line_id])

    create table(:release_settings, primary_key: false) do
      # In small letters.
      add :repository, :text, primary_key: true
      add :automatic, :boolean, null: false, default: false
      # Why Koba adds no release now.
      add :problem, :text
    end
  end
end
