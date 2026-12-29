defmodule Koba.Observer.Read do
  @moduledoc "The last good read of a repository, and the open tickets that it had."
  use Ecto.Schema

  @primary_key {:repository, :string, autogenerate: false}
  schema "repository_reads" do
    field :read_at, :utc_datetime
    # When this read started, or nil in one from before K55. A newer read of one ticket wins.
    field :started_at, :utc_datetime_usec
    field :tickets, {:array, :map}
  end
end
