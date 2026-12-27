defmodule Koba.Computers.Computer do
  @moduledoc "Another computer. The server has only the hash of its key."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "computers" do
    field :name, :string
    field :key_hash, :string
    # The last time that the server knows of a connection. Nil when there was none.
    field :last_seen_at, :utc_datetime_usec
    has_one :state, Koba.Computers.State
  end
end
