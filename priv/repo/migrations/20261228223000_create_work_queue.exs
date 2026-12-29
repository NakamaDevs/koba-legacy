defmodule Koba.Repo.Migrations.CreateWorkQueue do
  use Ecto.Migration

  def change do
    create table(:work_queue) do
      add :repository, :text, null: false
      add :number, :text, null: false
      add :title, :text, null: false
      add :position, :integer, null: false
      # "today", "week", or "later"
      add :due, :text, null: false, default: "today"
      add :after, :text
      add :options, :map, null: false, default: %{}
      # Not a reference: Koba saves it before the run is there.
      add :run_id, :binary_id
      add :by_hand, :boolean, null: false, default: false
      add :problem, :text
      add :failed_at, :utc_datetime_usec
      add :done_at, :utc_datetime_usec
      add :ended_at, :utc_datetime_usec
      add :added_at, :utc_datetime_usec, null: false
    end

    create unique_index(:work_queue, ["lower(repository)", :number],
             where: "ended_at is null",
             name: :work_queue_open
           )

    alter table(:work_runs) do
      # Why the queue holds the next step: "paused" or "files".
      add :held, :text
    end

    alter table(:work_settings) do
      # "off", "on", or "stopped" after three failures
      add :queue, :text, null: false, default: "off"
      add :queue_since, :utc_datetime_usec
      add :day_cost, :float
    end
  end
end
