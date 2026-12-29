defmodule Koba.Repo.Migrations.LinkAnalyticsRepairItems do
  use Ecto.Migration

  def change do
    create table(:analytics_repair_items, primary_key: false) do
      add :repair_id, :string, primary_key: true
      add :item_id, references(:plan_items, on_delete: :nilify_all)
    end

    create unique_index(:analytics_repair_items, [:item_id])
  end
end
