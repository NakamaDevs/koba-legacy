defmodule Koba.Mado.Entry do
  @moduledoc """
  One line of a conversation. The kinds are: `words` of the owner, `proposal` and `candidates` of Koba,
  `question` of Koba, `press` of the owner, `result` and `refused` of an action, and `end`.
  """
  use Ecto.Schema

  schema "mado_entries" do
    belongs_to :conversation, Koba.Mado.Conversation
    field :kind, :string
    field :text, :string, default: ""
    # A proposal has `action` and `fields`. The candidates have `proposals`.
    field :data, :map, default: %{}
    field :at, :utc_datetime_usec
  end
end
