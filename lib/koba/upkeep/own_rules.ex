defmodule Koba.Upkeep.OwnRules do
  @moduledoc "The rules of a repository without `.koba/board.json`: the draft, and the ones that the owner accepted."
  use Ecto.Schema

  schema "board_rules" do
    field :repository, :string
    field :draft, :string
    field :rules, :map
    field :accepted_at, :utc_datetime
    field :accepted_from, :string
    # The last read found the file, so these rules do not count.
    field :file_found, :boolean, default: false
  end
end
