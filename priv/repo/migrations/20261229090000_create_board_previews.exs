defmodule Koba.Repo.Migrations.CreateBoardPreviews do
  use Ecto.Migration

  # Only new tables. See docs/specs/k44-keep-the-board-current.md.
  def change do
    create table(:board_previews) do
      add :repository, :text, null: false
      add :task_run_id, :bigint, null: false
      add :state, :text, null: false
      add :back, :text
      add :rules, :map, null: false
      add :digest, :text, null: false
      add :counts, :map, null: false
      add :options, :map, null: false
      add :missing, {:array, :map}, null: false, default: []
      add :off_board, {:array, :bigint}, null: false, default: []
      add :clicks, {:array, :map}, null: false, default: []
      add :error, :text
      add :created_at, :utc_datetime, null: false
    end

    create index(:board_previews, [:repository])
    create index(:board_previews, [:task_run_id])

    create table(:board_rows) do
      add :preview_id, references(:board_previews, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :item, :map, null: false
      add :key, :text, null: false
      add :field, :text, null: false
      add :before, {:array, :text}, null: false
      add :after, {:array, :text}
      add :chosen, {:array, :text}
      add :rule, :text, null: false
      add :reason, :text, null: false
      add :sure, :boolean, null: false
      add :possible, :boolean, null: false
      add :mark, :text
      add :needs, :text
      add :state, :text, null: false
      add :note, :text
      add :back, :text
      add :back_note, :text
    end

    create index(:board_rows, [:preview_id])

    create table(:board_left_out) do
      add :repository, :text, null: false
      add :item_id, :text, null: false
      add :key, :text, null: false
      add :field, :text, null: false
      add :value, {:array, :text}, null: false
      add :after, {:array, :text}
      add :digest, :text, null: false
      add :number, :bigint, null: false
      add :title, :text, null: false
      add :url, :text, null: false
    end

    create unique_index(:board_left_out, [:repository, :item_id, :key])

    create table(:board_rules) do
      add :repository, :text, null: false
      add :draft, :text
      add :rules, :map
      add :accepted_at, :utc_datetime
      add :accepted_from, :text
    end

    create unique_index(:board_rules, [:repository])
  end
end
