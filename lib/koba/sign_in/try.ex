defmodule Koba.SignIn.Try do
  @moduledoc "A try to sign in that came back from the provider. It has nothing about the account."
  use Ecto.Schema

  schema "sign_ins" do
    # One start is good for one answer, so this is unique.
    field :start_hash, :string
    # signed_in, no_access, refused, or no_answer
    field :result, :string
    field :at, :utc_datetime_usec
    # service, passkey, github, invite, recovery, or request
    field :way, :string, default: "service"
  end
end
