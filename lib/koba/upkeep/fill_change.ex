defmodule Koba.Upkeep.FillChange do
  @moduledoc """
  One field of one issue that a run of `Koba.Upkeep.Fill` wants to fill in. `item` is the ID of the issue on
  GitHub, and `value_id` the ID of the type or the account. A `question` has no value: the owner decides.
  """
  use Ecto.Schema

  schema "field_fill_changes" do
    belongs_to :run, Koba.Upkeep.FillRun
    field :repository, :string
    field :item, :string
    field :number, :integer
    field :title, :string
    field :url, :string
    # "type" or "assignee"
    field :field, :string
    field :value, :string
    field :value_id, :string
    field :sure, :boolean, default: false
    field :reason, :string
    field :state, :string, default: "proposed"
    field :note, :string
  end
end
