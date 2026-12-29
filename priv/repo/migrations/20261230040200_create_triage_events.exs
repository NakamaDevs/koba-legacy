defmodule Koba.Repo.Migrations.CreateTriageEvents do
  use Ecto.Migration

  def change do
    create table(:triage_events) do
      add :repository, :text, null: false
      add :project, :text
      # "actions", "check", or "issue". Two sources of one problem are one event.
      add :sources, {:array, :text}, null: false, default: []
      add :title, :text, null: false
      add :text, :text
      add :place, :text
      add :version, :text
      add :url, :text
      add :fingerprint, :text, null: false
      add :count, :integer, null: false, default: 1
      add :score, :integer, null: false, default: 0
      add :state, :text, null: false, default: "new"
      add :triage, :map
      # The count at the last triage, so that Koba knows when the problem is much more frequent.
      add :triaged_count, :integer
      add :triaged_at, :utc_datetime
      add :sessions, :integer, null: false, default: 0
      # The open issue that already has this problem, and the time of the comment of Koba there.
      add :known_issue, :text
      add :commented_at, :utc_datetime
      add :first_at, :utc_datetime, null: false
      add :last_at, :utc_datetime, null: false
    end

    create unique_index(:triage_events, [:fingerprint])
    create index(:triage_events, [:state, :score])
  end
end
