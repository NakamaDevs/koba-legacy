defmodule Koba.Accounts.Passkey do
  @moduledoc "A passkey of an account. Koba has only the public key."
  use Ecto.Schema

  schema "account_passkeys" do
    belongs_to :account, Koba.Accounts.Account
    # In Base64 for an address, as the browser gives it.
    field :credential_id, :string
    field :key, :binary
    field :sign_count, :integer, default: 0
    field :name, :string
    field :inserted_at, :utc_datetime
    field :used_at, :utc_datetime
  end
end
