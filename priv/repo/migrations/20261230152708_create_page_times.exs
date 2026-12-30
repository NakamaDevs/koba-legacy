defmodule Koba.Repo.Migrations.CreatePageTimes do
  use Ecto.Migration

  # The time that Koba needed for its pages, one row for each day (#132). It has no path and no person.
  def change do
    create table(:page_times, primary_key: false) do
      add :day, :date, primary_key: true
      add :requests, :integer, null: false, default: 0
      add :total_ms, :bigint, null: false, default: 0
      add :slowest_ms, :integer, null: false, default: 0
    end
  end
end
