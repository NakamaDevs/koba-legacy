defmodule Koba.Repo.Migrations.AddMachineToWorkEnvironments do
  use Ecto.Migration

  def change do
    alter table(:work_environments) do
      # The engine of the virtual machine, such as "tart". Nil is a worktree without a machine.
      add :engine, :text
      # ready, works, or sleeps. Nil for a worktree.
      add :state, :text
      # The last command or change of state.
      add :used_at, :utc_datetime_usec
      # The memory limit of the guest.
      add :memory_mib, :integer
    end
  end
end
