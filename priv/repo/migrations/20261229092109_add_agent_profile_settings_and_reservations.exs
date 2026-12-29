defmodule Koba.Repo.Migrations.AddAgentProfileSettingsAndReservations do
  use Ecto.Migration

  def change do
    create table(:work_agent_settings, primary_key: false) do
      add :workspace, :text, primary_key: true
      add :profiles, :map, null: false
      add :policies, :map, null: false
    end

    create table(:work_agent_reservations, primary_key: false) do
      add :attempt_id, references(:work_attempts, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :workspace, references(:work_agent_settings, column: :workspace, type: :text),
        null: false

      add :profile_id, :text, null: false
      add :model, :text, null: false
      add :node, :text, null: false
      add :cents, :integer, null: false
    end

    create constraint(:work_agent_reservations, :positive_reserve, check: "cents > 0")
  end
end
