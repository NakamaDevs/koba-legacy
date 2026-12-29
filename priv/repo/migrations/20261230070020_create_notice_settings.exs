defmodule Koba.Repo.Migrations.CreateNoticeSettings do
  use Ecto.Migration

  # Only a new table. One row says what shows a notification: AppleScript or the browser (#87).
  def change do
    create table(:notice_settings) do
      add :show_by, :string, null: false
    end
  end
end
