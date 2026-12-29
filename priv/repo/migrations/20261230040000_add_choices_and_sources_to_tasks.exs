defmodule Koba.Repo.Migrations.AddChoicesAndSourcesToTasks do
  use Ecto.Migration

  def change do
    alter table(:task_settings) do
      # The projects of the task that the owner selected on the page, or nil for `koba.json`.
      add :choice, :map
      # The other settings of the page, for example the publication.
      add :options, :map, null: false, default: %{}
    end

    alter table(:task_runs) do
      # The projects of only this run.
      add :choice, :map
      # What a task without projects keeps: its output, its plan, or its numbers.
      add :result, :map
    end

    alter table(:plans) do
      # The finding, the notification, or the event that the draft comes from.
      add :source, :text
    end

    create unique_index(:plans, [:source], where: "source IS NOT NULL")
  end
end
