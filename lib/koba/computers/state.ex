defmodule Koba.Computers.State do
  @moduledoc "The last good state of a computer. The clones have text keys, because they are JSON."
  use Ecto.Schema

  @primary_key false
  schema "computer_states" do
    belongs_to :computer, Koba.Computers.Computer, type: :binary_id, primary_key: true
    field :version, :string
    field :rex, :string
    field :clones, {:array, :map}, default: []
    field :read_at, :utc_datetime_usec
  end
end
