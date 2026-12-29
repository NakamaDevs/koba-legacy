defmodule Koba.SignIn.Session do
  @moduledoc "A session of the owner on a server. The browser has its identifier, and this row only the hash."
  use Ecto.Schema

  schema "sign_in_sessions" do
    field :id_hash, :string
    # The settings that the sign-in had. With other ones, the session is over.
    field :settings_hash, :string
    field :ends_at, :utc_datetime_usec
    # The account of the person. Nil for a session from before the accounts (#57).
    field :account_id, :integer
    field :started_at, :utc_datetime
    # The last time that the person used a passkey in this session.
    field :confirmed_at, :utc_datetime
  end
end
