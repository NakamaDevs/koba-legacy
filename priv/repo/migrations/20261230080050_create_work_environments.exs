defmodule Koba.Repo.Migrations.CreateWorkEnvironments do
  use Ecto.Migration

  def change do
    create table(:work_environments, primary_key: false) do
      # A small number. The ports of the worktree come from it.
      add :slot, :integer, primary_key: true
      # The computer and the full folder. One worktree has one environment.
      add :worktree, :text, null: false
      # Not a reference: the environment stays until Koba removes the worktree.
      add :run_id, :binary_id
      add :repository, :text, null: false
      add :number, :text
      # The label of the Rex server. Nil is the computer of Koba.
      add :server, :text
      # The name of the temporary folder.
      add :name, :text, null: false
      add :database, :text, null: false
      # The first port, and how many ports follow it.
      add :port, :integer, null: false
      add :ports, :integer, null: false
      add :added_at, :utc_datetime_usec, null: false
    end

    create unique_index(:work_environments, [:worktree])
    create index(:work_environments, [:run_id])
  end
end
