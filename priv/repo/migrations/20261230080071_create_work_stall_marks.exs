defmodule Koba.Repo.Migrations.CreateWorkStallMarks do
  use Ecto.Migration

  def change do
    # The owner said that a stall can stay, so its time starts again. See `Koba.Work.Stalls`.
    create table(:work_stall_marks, primary_key: false) do
      add :key, :text, primary_key: true
      add :kept_at, :utc_datetime, null: false
    end
  end
end
