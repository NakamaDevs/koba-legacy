defmodule Koba.Repo.Migrations.CreateRunGroups do
  use Ecto.Migration

  def change do
    create table(:run_groups, primary_key: false) do
      add :key, :text, primary_key: true
      # "failure", "correction", or "return"
      add :kind, :text, null: false
      add :repository, :text, null: false
      add :step, :integer
      add :title, :text, null: false
      add :count, :integer, null: false, default: 0
      # The tickets, the seconds, the cost, and the cleaned texts of the group.
      add :data, :map, null: false, default: %{}
      add :cause, :text
      add :proof, :text
      add :sure, :text
      # "found", "ticket", "owner", "limit", "helped", or "came_back"
      add :state, :text, null: false, default: "found"
      add :note, :text
      add :judged_count, :integer
      add :ticket_count, :integer
      add :ticketed_at, :utc_datetime
      add :measured_at, :utc_datetime
      add :first_at, :utc_datetime
      add :last_at, :utc_datetime
      add :updated_at, :utc_datetime, null: false
    end
  end
end
