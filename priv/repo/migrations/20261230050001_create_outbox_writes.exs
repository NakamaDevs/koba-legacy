defmodule Koba.Repo.Migrations.CreateOutboxWrites do
  use Ecto.Migration

  # Only new tables: the writes to a tracker and the pushes that wait for their destination (#141, #50), the
  # last look of each person (#48), and the accepted first run of the fields of a repository (#49).
  def change do
    create table(:outbox_writes) do
      # The same write has the same key, so a second request adds nothing.
      add :key, :text, null: false
      add :kind, :text, null: false
      add :repository, :text, null: false
      add :ticket, :text
      add :action, :text, null: false
      add :payload, :map, null: false, default: %{}
      add :expected, :map, null: false, default: %{}
      add :state, :text, null: false, default: "pending"
      add :reason, :text
      add :attempts, :integer, null: false, default: 0
      add :result, :map
      add :run_id, :uuid
      add :next_at, :utc_datetime, null: false
      add :claimed_at, :utc_datetime
      add :delivered_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    create unique_index(:outbox_writes, [:key])
    create index(:outbox_writes, [:state, :next_at])

    create table(:people_looks, primary_key: false) do
      add :person, :text, primary_key: true
      add :looked_at, :utc_datetime, null: false
      # The keys of the items that the person saw, so that a new one is new one time.
      add :seen, {:array, :text}, null: false, default: []
      add :told, {:array, :text}, null: false, default: []
    end
  end
end
