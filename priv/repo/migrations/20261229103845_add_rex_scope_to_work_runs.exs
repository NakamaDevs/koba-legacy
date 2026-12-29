defmodule Koba.Repo.Migrations.AddRexScopeToWorkRuns do
  use Ecto.Migration

  def change do
    alter table(:work_runs) do
      add :rex_scope, :map
    end
  end
end
