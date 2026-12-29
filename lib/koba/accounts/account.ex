defmodule Koba.Accounts.Account do
  @moduledoc "A person who can sign in to a server: the owner, or a guest who can only read. See #57."
  use Ecto.Schema

  schema "accounts" do
    # "owner" or "guest"
    field :role, :string
    field :name, :string
    # The random name of the account for a passkey.
    field :handle, :binary
    field :github_id, :integer
    field :github_login, :string
    field :recovery_hash, :string
    # The repositories that a guest sees.
    field :projects, {:array, :string}, default: []
    field :inserted_at, :utc_datetime
    has_many :passkeys, Koba.Accounts.Passkey
  end
end
