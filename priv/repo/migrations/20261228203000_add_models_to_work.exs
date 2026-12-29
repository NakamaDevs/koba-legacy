defmodule Koba.Repo.Migrations.AddModelsToWork do
  use Ecto.Migration

  # Only new columns: another Koba can work on this database during the migration.
  # See docs/specs/k50-model-of-a-step.md.
  def change do
    alter table(:work_settings) do
      add :models, :map, null: false, default: %{}
      add :short_reviews, :boolean, null: false, default: false
    end

    alter table(:work_attempts) do
      add :asked_model, :text
      add :model, :text
    end
  end
end
