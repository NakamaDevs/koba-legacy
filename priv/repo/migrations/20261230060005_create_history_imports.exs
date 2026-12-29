defmodule Koba.Repo.Migrations.CreateHistoryImports do
  use Ecto.Migration

  # Each row that came from the history of another Koba, so that a second move makes no copy. See issue 111.
  def change do
    create table(:history_imports, primary_key: false) do
      add :source, :text, primary_key: true
      add :name, :text, primary_key: true
      add :old_id, :text, primary_key: true
      add :new_id, :text, null: false
    end
  end
end
