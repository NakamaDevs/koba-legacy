defmodule Koba.Tasks.Run do
  @moduledoc """
  One run of a task. `steps` has the state of each step by its key. The steps that each
  project does by itself are in the items.
  """
  use Ecto.Schema

  schema "task_runs" do
    field :task_id, :string
    field :trigger, :string
    field :slot, :utc_datetime
    field :state, :string
    field :steps, :map, default: %{}
    field :error, :string
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime
    field :judged, :boolean, default: false
    # The projects of only this run, and what a task without projects keeps.
    field :choice, :map
    field :result, :map
    has_many :items, Koba.Tasks.Item, preload_order: [asc: :name]
  end
end
