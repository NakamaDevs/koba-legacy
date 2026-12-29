defmodule Koba.People.Look do
  @moduledoc """
  The last look of a person at the page People: the time, the items that the person saw, and the items that a
  notification already told. So a new item is new one time.
  """
  use Ecto.Schema

  @primary_key {:person, :string, autogenerate: false}
  schema "people_looks" do
    field :looked_at, :utc_datetime
    field :seen, {:array, :string}, default: []
    field :told, {:array, :string}, default: []
  end
end
