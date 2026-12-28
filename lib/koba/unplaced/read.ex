defmodule Koba.Unplaced.Read do
  @moduledoc "The last good read of the open tickets that have no project of the workspace file."
  use Ecto.Schema

  @primary_key {:id, :integer, autogenerate: false}
  schema "unplaced_reads" do
    field :read_at, :utc_datetime
    field :tickets, {:array, :map}
  end
end
