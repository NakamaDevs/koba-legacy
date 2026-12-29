defmodule Koba.Work.Reservation do
  @moduledoc "The fixed budget and identity of one admitted model attempt."
  use Ecto.Schema

  @primary_key {:attempt_id, :binary_id, autogenerate: false}
  schema "work_agent_reservations" do
    field :workspace, :string
    field :profile_id, :string
    field :model, :string
    field :node, :string
    field :cents, :integer
  end
end
