defmodule Koba.Computers.Code do
  @moduledoc "The present code that adds a computer. There is at most one, and only its hash is here."
  use Ecto.Schema

  schema "computer_codes" do
    field :name, :string
    field :code_hash, :string
    field :expires_at, :utc_datetime_usec
  end
end
