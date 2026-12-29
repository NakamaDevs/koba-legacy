defmodule Koba.Service.Mark do
  @moduledoc "One start of Koba, with the time without service before it. See `Koba.Service`."
  use Ecto.Schema

  schema "service_marks" do
    field :version, :string
    field :started_at, :utc_datetime
    # The last sign of life. Without `stopped_at`, Koba ended at about this time.
    field :alive_at, :utc_datetime
    field :stopped_at, :utc_datetime
    # The seconds without service before this start, or nil for the first start.
    field :down_seconds, :integer
    # The work of the start: its milliseconds, the runs that it took again, and its time.
    field :reconcile_ms, :integer
    field :reconciled_runs, :integer
    field :reconciled_at, :utc_datetime
  end
end
