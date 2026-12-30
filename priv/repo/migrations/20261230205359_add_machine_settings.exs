defmodule Koba.Repo.Migrations.AddMachineSettings do
  use Ecto.Migration

  # Where the check programs of a ticket run, the free memory and the free disk that must stay when Koba
  # makes a machine, and the idle time after which a machine sleeps. See
  # `docs/specs/k118-machine-for-each-ticket.md`.
  def change do
    alter table(:work_settings) do
      add :checks_place, :string, null: false, default: "host"
      add :machine_memory_reserve, :integer, null: false, default: 4096
      add :machine_disk_reserve, :integer, null: false, default: 10_240
      add :machine_idle, :integer, null: false, default: 10
    end
  end
end
