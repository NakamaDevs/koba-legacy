defmodule Koba.Delivery.Check do
  @moduledoc "What Koba itself saw at one destination of one version. See `Koba.Delivery.Destinations`."
  use Ecto.Schema

  schema "delivery_checks" do
    field :repository, :string
    field :version, :string
    field :destination, :string
    # "verified", "failed", or "pending"
    field :state, :string
    field :text, :string
    field :checked_at, :utc_datetime
  end
end
