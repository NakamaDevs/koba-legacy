defmodule Koba.Repo.Migrations.CreateHomeVisits do
  use Ecto.Migration

  # One row for the one owner: when Home was open last, and when the visit before ended. Home shows what
  # changed since then (#128, #120).
  def change do
    create table(:home_visits) do
      add :seen_at, :utc_datetime, null: false
      add :previous_at, :utc_datetime
    end
  end
end
