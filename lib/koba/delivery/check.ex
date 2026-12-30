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

  @doc """
  The state of a look in plain words. The pages use this text, and no page shows the name of a state (#75).
  Each state has its words here, and only here.
  """
  def text("verified"), do: "Verified"
  def text("failed"), do: "Failed"
  def text("pending"), do: "Not verified yet"
  def text(nil), do: ""
  def text(state), do: state |> to_string() |> String.replace("_", " ")
end
