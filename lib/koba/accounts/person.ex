defmodule Koba.Accounts.Person do
  @moduledoc """
  A GitHub account on the list of the owner: invited, with a request for access, refused, or blocked. The
  numeric ID is unique, so one account has one row and one request.
  """
  use Ecto.Schema

  schema "account_people" do
    field :github_id, :integer
    field :login, :string
    # "invited", "asked", "refused", or "blocked"
    field :state, :string
    field :asked_at, :utc_datetime
    field :answered_at, :utc_datetime
    field :inserted_at, :utc_datetime
  end
end
