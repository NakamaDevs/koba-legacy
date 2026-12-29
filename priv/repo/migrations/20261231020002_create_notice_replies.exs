defmodule Koba.Repo.Migrations.CreateNoticeReplies do
  use Ecto.Migration

  # The answers of the owner in a thread of Discord. One message of Discord has one row. See #104.
  def change do
    create table(:notice_replies) do
      add :thread, :text, null: false
      # The identifier of the message in Discord.
      add :message, :text, null: false
      add :question_id, :bigint
      # "answered", or why Koba did not take the answer.
      add :result, :text, null: false
      add :at, :utc_datetime, null: false
    end

    create unique_index(:notice_replies, [:message])
  end
end
