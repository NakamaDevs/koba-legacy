defmodule Koba.Mado.Conversation do
  @moduledoc """
  One conversation of the owner with Koba in the interface Mado: one request and all that came from it.
  See `docs/specs/k102-mado-a2ui.md`.
  """
  use Ecto.Schema

  schema "mado_conversations" do
    # The first words of the owner.
    field :title, :string
    # "open" or "closed"
    field :state, :string, default: "open"
    # The ticket, the run, and the plan of the work, when the conversation has one.
    field :repository, :string
    field :number, :string
    field :run_id, :binary_id
    field :plan_id, :integer
    field :created_at, :utc_datetime_usec
    field :changed_at, :utc_datetime_usec
    has_many :entries, Koba.Mado.Entry, preload_order: [asc: :id]
  end
end
