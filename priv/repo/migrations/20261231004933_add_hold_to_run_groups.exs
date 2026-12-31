defmodule Koba.Repo.Migrations.AddHoldToRunGroups do
  use Ecto.Migration

  # A cause that makes the active runs wrong holds them until its correction is done. Without the word of the
  # judge, nothing holds. `continued` has the runs that the owner continued before the correction (#168).
  def change do
    alter table(:run_groups) do
      add :hold, :boolean, null: false, default: false
      add :continued, {:array, :string}, null: false, default: []
    end
  end
end
