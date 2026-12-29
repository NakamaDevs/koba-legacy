defmodule Koba.Observer.Failure do
  @moduledoc "The time of the last read of a repository that failed. A good read removes it."
  use Ecto.Schema

  @primary_key {:repository, :string, autogenerate: false}
  schema "read_failures" do
    field :failed_at, :utc_datetime
    # Why, in plain words, from `Koba.FailedReads`. It names a ticket that was not saved.
    field :reason, :string
  end
end
