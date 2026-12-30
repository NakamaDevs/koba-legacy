defmodule Koba.Repo.Migrations.AddCauseKeyToRunGroups do
  use Ecto.Migration

  # The groups that have one cause share this key, so they share one ticket (#168).
  def change do
    alter table(:run_groups) do
      add :cause_key, :string
    end

    create index(:run_groups, [:cause_key])
  end
end
