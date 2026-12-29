defmodule Koba.Work.Subscription do
  @moduledoc """
  What one subscription of the owner last said about its limit. The ID is `adapter:account:node`. Koba keeps
  no sign-in secret here. See `Koba.Work.Subscriptions`.
  """
  use Ecto.Schema

  @primary_key {:id, :string, autogenerate: false}
  schema "work_subscriptions" do
    field :adapter, :string
    field :account, :string
    field :node, :string
    # "allowed", "allowed_warning", or "rejected", as the program said it. Nil is not known.
    field :status, :string
    field :limit_type, :string
    # A part from 0 to 1, or nil when the program gave no number.
    field :utilization, :float
    field :resets_at, :utc_datetime
    field :seen_at, :utc_datetime
  end
end
