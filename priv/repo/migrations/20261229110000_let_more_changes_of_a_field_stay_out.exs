defmodule Koba.Repo.Migrations.LetMoreChangesOfAFieldStayOut do
  use Ecto.Migration

  # Two rules can change the same field, and the owner can leave out both. See
  # docs/specs/k44-keep-the-board-current.md.
  def change do
    drop unique_index(:board_left_out, [:repository, :item_id, :key])
    create unique_index(:board_left_out, [:repository, :item_id, :key, :digest])
  end
end
