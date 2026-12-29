defmodule Koba.Repo.Migrations.AddPauseMessagesAndTabsToWork do
  use Ecto.Migration

  def change do
    alter table(:work_runs) do
      # Nothing, "pausing", or "paused". The state of the run stays as it is. See `Koba.Work.Pause`.
      add :pause, :text
      add :paused_at, :utc_datetime_usec
      # "one", "all", or "aside"
      add :pause_by, :text
      # Why the pause waits, for example for a program that pushes.
      add :pause_text, :text
      # The last list of the other tabs of the ticket, such as `server`. See `Koba.Work.Tabs`.
      add :tabs, {:array, :map}, null: false, default: []
      # When Koba closed the tabs of the run, and why it could not.
      add :tabs_closed_at, :utc_datetime_usec
      add :tabs_problem, :text
    end

    alter table(:work_queue) do
      add :aside_at, :utc_datetime_usec
      add :aside_why, :text
      add :aside_step, :integer
      # "page" or "program"
      add :aside_by, :text
      # If "Bring back" put it at the first place.
      add :back, :boolean, null: false, default: false
    end

    alter table(:work_settings) do
      # The state of the queue before "Pause all".
      add :queue_before, :text
    end

    alter table(:work_messages) do
      # "owner", "program", or "koba"
      add :author, :text, null: false, default: "owner"
      # "after" the current command, or "interrupt"
      add :way, :text, null: false, default: "after"
      # The attempt that works when the message comes, and the name of a message from the tab.
      add :attempt_id, :binary_id
      add :key, :text
      # The step of the next session that gets a message without its proof.
      add :moved_to, :integer
      add :answered_at, :utc_datetime_usec
    end

    create index(:work_messages, [:run_id, :key])
  end
end
