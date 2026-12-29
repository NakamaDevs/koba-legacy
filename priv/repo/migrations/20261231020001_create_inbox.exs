defmodule Koba.Repo.Migrations.CreateInbox do
  use Ecto.Migration

  # The sources, the rules, and the items of the inbox of each workspace. See #143.
  def change do
    create table(:inbox_sources) do
      add :workspace_id, :text, null: false
      # "tracker", "slack", "mail", or "monitoring"
      add :kind, :text, null: false
      add :name, :text, null: false
      add :settings, :map, null: false, default: %{}
      # The name of the variable of the environment that has the key. Never the key.
      add :secret_name, :text
      # "on", "off", or "revoked"
      add :state, :text, null: false, default: "on"
      add :error, :text
      add :read_at, :utc_datetime
      add :inserted_at, :utc_datetime, null: false
    end

    create unique_index(:inbox_sources, [:workspace_id, :name])

    create table(:inbox_rules) do
      add :workspace_id, :text, null: false
      add :source_id, references(:inbox_sources, on_delete: :delete_all)
      add :words, :text, null: false, default: ""
      add :sender, :text, null: false, default: ""
      add :repository, :text, null: false
      # "ticket", "draft", or "inbox"
      add :action, :text, null: false, default: "draft"
      add :inserted_at, :utc_datetime, null: false
    end

    create index(:inbox_rules, [:workspace_id])

    create table(:inbox_items) do
      add :workspace_id, :text, null: false
      add :source_id, references(:inbox_sources, on_delete: :delete_all), null: false
      # The identifier of the message in its source. Koba does not keep the body.
      add :reference, :text, null: false
      add :fingerprint, :text, null: false
      add :version, :text, null: false
      add :title, :text, null: false
      add :owner, :text
      add :severity, :text, null: false, default: "low"
      add :deadline, :date
      add :repository, :text
      # "inbox", "proposed", "ticket", or "dismissed"
      add :state, :text, null: false, default: "inbox"
      add :reason, :text
      add :count, :integer, null: false, default: 1
      add :related, {:array, :text}, null: false, default: []
      add :first_at, :utc_datetime, null: false
      add :last_at, :utc_datetime, null: false
    end

    create unique_index(:inbox_items, [:source_id, :reference])
    create index(:inbox_items, [:workspace_id, :state])
    create index(:inbox_items, [:workspace_id, :fingerprint])
  end
end
