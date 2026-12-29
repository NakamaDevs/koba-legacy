defmodule Koba.Upkeep.LeftOut do
  @moduledoc "A change that the owner does not want, for as long as the value on GitHub and the rules stay the same."
  use Ecto.Schema

  schema "board_left_out" do
    field :repository, :string
    field :item_id, :string
    field :key, :string
    field :field, :string
    field :value, {:array, :string}
    field :after, {:array, :string}

    # Of the rules, the rule of this change, and its value when it is sure. An item can have more than one change of
    # the same field here, each from another rule.
    field :digest, :string
    field :number, :integer
    field :title, :string
    field :url, :string
  end
end
