defmodule Koba.Repo.Migrations.CreateRepositoryGroups do
  use Ecto.Migration

  # A name for a list of repositories. See issue 9.
  def change do
    create table(:repository_groups) do
      add :name, :text, null: false
      add :repositories, {:array, :text}, null: false, default: []
      add :changed_at, :utc_datetime, null: false
    end

    create unique_index(:repository_groups, ["lower(name)"], name: :repository_groups_name)
  end
end
