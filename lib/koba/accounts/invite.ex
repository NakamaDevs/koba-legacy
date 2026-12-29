defmodule Koba.Accounts.Invite do
  @moduledoc "An invite that works one time, for 7 days. The row has only the hash of its code."
  use Ecto.Schema

  schema "account_invites" do
    field :code_hash, :string
    field :role, :string, default: "guest"
    field :ends_at, :utc_datetime
    field :used_at, :utc_datetime
    field :account_id, :integer
    field :inserted_at, :utc_datetime
  end
end
