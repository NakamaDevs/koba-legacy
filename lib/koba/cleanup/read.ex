defmodule Koba.Cleanup.Read do
  @moduledoc "The last read of the leftovers and the last good read of the closed tickets."
  use Ecto.Schema

  @primary_key {:id, :integer, autogenerate: false}
  schema "cleanup_reads" do
    field :disk, :map, default: %{"items" => [], "shared" => []}
    field :read_at, :utc_datetime
    # When the last good read of the closed tickets started, or nil in one from before K55.
    field :started_at, :utc_datetime_usec
    field :closed, :map, default: %{"tickets" => []}
  end
end
