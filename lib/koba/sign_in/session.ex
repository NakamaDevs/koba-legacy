defmodule Koba.SignIn.Session do
  @moduledoc "A session of the owner on a server. The browser has its identifier, and this row only the hash."
  use Ecto.Schema

  schema "sign_in_sessions" do
    field :id_hash, :string
    # The settings that the sign-in had. With other ones, the session is over.
    field :settings_hash, :string
    field :ends_at, :utc_datetime_usec
  end
end
