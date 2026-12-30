defmodule Koba.Tasks.Setting do
  @moduledoc "What Koba knows about the schedule of a task: since when it applies, and if it is paused."
  use Ecto.Schema

  @primary_key {:task_id, :string, autogenerate: false}
  schema "task_settings" do
    field :schedule, :map
    field :since, :utc_datetime
    field :paused, :boolean, default: false
    # The projects that the owner selected on the page. Without it, `koba.json` decides.
    field :choice, :map
    field :options, :map, default: %{}

    # The workspace that the schedule belongs to, from `Koba.Workspaces.Identity`. Nil in an old row.
    field :workspace_id, :string
  end
end
