defmodule Koba.Outbox.Write do
  @moduledoc """
  One write to a tracker, or one push, that waits for its destination. See `Koba.Outbox.Queue`.

  `key` is stable: the same write has the same key. `payload` says what to write, and `expected` what the
  destination had when Koba made the entry. Neither has a secret: the adapter reads the sign-in when it sends.
  """
  use Ecto.Schema

  @states ~w(pending claimed blocked conflict delivered ended)

  schema "outbox_writes" do
    field :key, :string
    # "tracker" or "git"
    field :kind, :string
    field :repository, :string
    field :ticket, :string
    field :action, :string
    field :payload, :map, default: %{}
    field :expected, :map, default: %{}
    field :state, :string, default: "pending"
    field :reason, :string
    # The number of sends. A look at the destination is not a send.
    field :attempts, :integer, default: 0
    field :result, :map
    field :run_id, Ecto.UUID
    field :next_at, :utc_datetime
    field :claimed_at, :utc_datetime
    field :delivered_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  def states, do: @states
end
