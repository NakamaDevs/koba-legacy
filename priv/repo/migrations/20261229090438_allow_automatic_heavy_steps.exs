defmodule Koba.Repo.Migrations.AllowAutomaticHeavySteps do
  use Ecto.Migration

  def up do
    alter table(:work_settings) do
      modify :heavy_steps, :integer, null: true, default: nil
    end
  end

  def down do
    execute "UPDATE work_settings SET heavy_steps = 2 WHERE heavy_steps IS NULL"

    alter table(:work_settings) do
      modify :heavy_steps, :integer, null: false, default: 2
    end
  end
end
