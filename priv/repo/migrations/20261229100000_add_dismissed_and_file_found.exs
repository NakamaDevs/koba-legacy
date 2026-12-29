defmodule Koba.Repo.Migrations.AddDismissedAndFileFound do
  use Ecto.Migration

  # Only new columns with a default. See docs/specs/k44-keep-the-board-current.md.
  def change do
    alter table(:task_alerts) do
      add :dismissed, :boolean, null: false, default: false
    end

    alter table(:board_rules) do
      add :file_found, :boolean, null: false, default: false
    end
  end
end
