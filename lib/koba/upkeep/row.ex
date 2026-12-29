defmodule Koba.Upkeep.Row do
  @moduledoc """
  One change of one field in a preview. `item` is the copy of the issue or the pull request from the preview.

  `state` is `proposed`, `left_out`, `accepted` (not started), `working`, `changed`, `skipped`, or `failed`. A row
  that stays `working` is one that GitHub can have changed, but Koba could not see it. `back` is `working`, `back`, `stays`, or `failed`.
  """
  use Ecto.Schema

  schema "board_rows" do
    belongs_to :preview, Koba.Upkeep.Preview
    field :position, :integer
    field :item, :map
    field :key, :string
    field :field, :string
    field :before, {:array, :string}
    field :after, {:array, :string}
    field :chosen, {:array, :string}
    field :rule, :string
    field :reason, :string
    field :sure, :boolean
    field :possible, :boolean
    field :mark, :string
    field :needs, :string
    field :state, :string, default: "proposed"
    field :note, :string
    field :back, :string
    field :back_note, :string
  end
end
