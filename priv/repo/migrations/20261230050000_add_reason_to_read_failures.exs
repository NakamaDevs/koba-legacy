defmodule Koba.Repo.Migrations.AddReasonToReadFailures do
  use Ecto.Migration

  # Only a new column. The page says why a read failed, and which ticket has old data (#110).
  def change do
    alter table(:read_failures) do
      add :reason, :text
    end
  end
end
