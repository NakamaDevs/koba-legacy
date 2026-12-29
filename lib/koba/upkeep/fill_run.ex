defmodule Koba.Upkeep.FillRun do
  @moduledoc "One run that fills in missing fields of the issues of a repository. See `Koba.Upkeep.Fill`."
  use Ecto.Schema

  schema "field_fill_runs" do
    field :repository, :string

    # "preview" has written nothing. "done" wrote its changes, "back" took them back, and "failed" did not read.
    field :state, :string, default: "preview"
    field :dry, :boolean, default: true
    # If the sure changes went without a click, after the first accepted run.
    field :by_itself, :boolean, default: false
    field :error, :string
    field :started_at, :utc_datetime
    field :accepted_at, :utc_datetime
    field :back_at, :utc_datetime
    has_many :changes, Koba.Upkeep.FillChange, foreign_key: :run_id, preload_order: [asc: :number]
  end
end
