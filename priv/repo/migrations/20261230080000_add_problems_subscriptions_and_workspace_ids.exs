defmodule Koba.Repo.Migrations.AddProblemsSubscriptionsAndWorkspaceIds do
  use Ecto.Migration

  def change do
    alter table(:work_settings) do
      # If a step can use a paid API key of the shell, and if a paid profile can take the place of one with a
      # limit. Only the owner turns these on.
      add :paid_keys, :boolean, null: false, default: false
      add :paid_fallback, :boolean, null: false, default: false
      # For each kind of step: the first profile, the second one, or "wait".
      add :choices, :map, null: false, default: %{}
    end

    alter table(:work_queue) do
      add :failure, :text
      add :workspace_id, :text
    end

    alter table(:work_runs) do
      add :workspace_id, :text
      add :workspace_version, :text
      # The finished run of the same ticket that this run continues, and why.
      add :follow_up_of, :binary_id
      add :follow_up_reason, :text
    end

    alter table(:work_attempts) do
      add :workspace_id, :text
      add :adapter, :text
      add :profile_id, :text
      add :tokens_in, :bigint
      add :tokens_out, :bigint

      # The conversation that this attempt continues with a handoff, and why it could not resume it.
      add :continues_id, :binary_id
      add :continue_reason, :text
      # The free memory and the free disk space at the start, in MiB, for `Koba.Work.Workload`.
      add :start_memory, :integer
      add :start_disk, :integer
    end

    alter table(:notices) do
      add :workspace_id, :text
    end

    create index(:work_runs, [:workspace_id])
    create index(:work_runs, [:follow_up_of])

    create table(:work_subscriptions, primary_key: false) do
      add :id, :text, primary_key: true
      add :adapter, :text, null: false
      add :account, :text, null: false
      add :node, :text, null: false
      add :status, :text
      add :limit_type, :text
      add :utilization, :float
      add :resets_at, :utc_datetime
      add :seen_at, :utc_datetime
    end

    create table(:work_workload_samples) do
      add :step, :integer, null: false
      add :kind, :text, null: false
      add :seconds, :integer, null: false
      add :memory, :integer
      add :disk, :integer
      add :processor, :integer
      add :at, :utc_datetime, null: false
    end

    create index(:work_workload_samples, [:step, :kind, :at])
  end
end
