defmodule Koba.Repo.Migrations.CreateNotices do
  use Ecto.Migration

  # Only new tables. See docs/specs/k49-notifications-and-discord.md.
  def change do
    create table(:notice_messages) do
      add :kind, :text, null: false
      add :thread, :text
      add :text, :text, null: false
      add :key, :text, null: false
      add :state, :text, null: false, default: "waiting"
      add :unsure, :boolean, null: false, default: false
      add :tries, :integer, null: false, default: 0
      add :error, :text
      add :next_at, :utc_datetime, null: false
      add :delivered_at, :utc_datetime
    end

    create unique_index(:notice_messages, [:key])

    create table(:notices) do
      add :key, :text, null: false
      add :kind, :text, null: false
      add :source, :text, null: false
      add :title, :text, null: false
      add :text, :text, null: false
      add :path, :text, null: false
      add :state, :text, null: false, default: "new"
      add :count, :integer, null: false, default: 1
      add :subject, :text
      add :repository, :text
      add :number, :text
      add :run_id, :uuid
      add :rex, :boolean, null: false, default: false
      add :discord, :boolean, null: false, default: false
      add :message_id, references(:notice_messages, on_delete: :nilify_all)
      add :answer_id, references(:notice_messages, on_delete: :nilify_all)
      add :first_at, :utc_datetime, null: false
      add :last_at, :utc_datetime, null: false
      add :settled_at, :utc_datetime
      add :done_at, :utc_datetime
    end

    # The same event has at most one notification that is not done.
    create unique_index(:notices, [:key], where: "state <> 'done'", name: :notices_open)
    create index(:notices, [:run_id])
    create index(:notices, [:message_id])
    create index(:notices, [:answer_id])

    create table(:notice_projects) do
      add :repository, :text, null: false
      add :changed_at, :utc_datetime, null: false
    end

    create unique_index(:notice_projects, [:repository])
  end
end
