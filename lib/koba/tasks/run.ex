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

    # The workspace of the task when the run started, from `Koba.Workspaces.Identity`. Nil in an old run.
    field :workspace_id, :string
    has_many :items, Koba.Tasks.Item, preload_order: [asc: :name]
  end

  @doc """
  The state of a run, of a step, or of a check in plain words. The pages use this text, and no page shows
  the name of a state (#75). Each state has its words here, and only here.
  """
  def text("waiting"), do: "waiting"
  def text("running"), do: "running"
  def text("done"), do: "done"
  def text("problem"), do: "found a problem"
  def text("failed"), do: "error"
  def text("skipped"), do: "skipped"
  def text("tried"), do: "dry run"
  def text("stopped"), do: "stopped"
  def text("interrupted"), do: "interrupted"
  def text(nil), do: ""
  def text(state), do: state |> to_string() |> String.replace("_", " ")
end
