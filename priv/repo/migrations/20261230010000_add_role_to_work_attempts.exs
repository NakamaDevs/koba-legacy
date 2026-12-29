defmodule Koba.Repo.Migrations.AddRoleToWorkAttempts do
  use Ecto.Migration

  def change do
    alter table(:work_attempts) do
      # nil, "break" for the second reviewer, or "verify" for the session that repeats its findings
      add :role, :text
    end
  end
end
