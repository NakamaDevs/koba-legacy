defmodule Koba.Work.Run do
  @moduledoc "The work of one agent on one ticket. Its ID is also the ID of the conversation."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: false}
  schema "work_runs" do
    field :repository, :string
    field :number, :string
    field :title, :string
    # "headless" or "rex"
    field :place, :string
    # "single" is one conversation for all steps, and "steps" has an attempt for each step.
    field :mode, :string, default: "single"
    # What takes the run from step to step: "runner" is `Koba.Work.Runner` alone, and "flow" uses
    # `Koba.Flow.Engine`. A run keeps the one that it started with.
    field :engine, :string, default: "runner"
    # The durable turn, the step that it must start or nil, and a count of what came for the run.
    field :turn, :integer, default: 0
    field :turn_step, :integer
    field :wakes, :integer, default: 0
    # If the repository has no checks, so that Koba must ask before its first push.
    field :unchecked, :boolean, default: false
    # The last stop that a notification told. See `Koba.Work.Notice`.
    field :told, :string
    # The label of the Rex server. Nil is the server of this computer.
    field :server, :string
    # A fingerprint of the original workspace, node and executable. Old runs have no scope.
    field :rex_scope, :map

    # The workspace and its settings version at the start. A run keeps them. Nil in a run from before K122.
    field :workspace_id, :string
    field :workspace_version, :string

    # The finished run of the same ticket that this run continues, and why. Its decisions stay closed.
    field :follow_up_of, :binary_id
    field :follow_up_reason, :string
    field :session, :string
    field :block, :string
    field :clone, :string
    field :folder, :string
    field :branch, :string
    # The first message, to start again when the program ended before it read it.
    field :prompt, :string, default: ""
    field :may_push, :boolean, default: false
    # The parts of the repository that the ticket names, for the files in `.koba`.
    field :parts, {:array, :string}, default: []
    field :state, :string, default: "starting"
    field :step, :integer
    field :step_text, :string
    field :message, :string
    field :events, {:array, :map}, default: []
    field :seen, :integer, default: 0
    field :cost, :float, default: 0.0
    # Since when the next step waits for a place, and the step that the owner selected for it.
    field :queued_at, :utc_datetime_usec
    field :queued_step, :integer
    # Why the queue holds this step: "paused" or "files". See `Koba.Work.Queue`.
    field :held, :string
    # The step that a call of the runner names. Only this process has it.
    field :chosen_step, :integer, virtual: true

    # The criteria of the ticket at the start, or nil in a run from before K55. At the end, what is open with
    # its reason, and the proof of each other one by its identifier. See `Koba.Work.Scope`.
    field :criteria, {:array, :map}
    field :left_open, {:array, :map}
    field :proofs, :map
    # When the ticket closed, if Koba ended the run because of that.
    field :ticket_closed_at, :utc_datetime
    # The last look at its folder: "here", "gone", or "unknown". See `Koba.Work.Worktree`.
    field :worktree, :string
    field :worktree_at, :utc_datetime_usec

    # Nothing, "pausing", or "paused", since when, by what ("one", "all", or "aside"), and why a pause
    # waits. The state of the run stays as it is. See `Koba.Work.Pause`.
    field :pause, :string
    field :paused_at, :utc_datetime_usec
    field :pause_by, :string
    field :pause_text, :string
    # The other tabs of the ticket, such as `server`, at the last look. See `Koba.Work.Tabs`.
    field :tabs, {:array, :map}, default: []
    field :tabs_closed_at, :utc_datetime_usec
    field :tabs_problem, :string

    # The list of the steps at the start, from `.koba/steps.json` of the default branch. A run keeps it. Nil in
    # a run from before K40. See `Koba.Work.StepsList`.
    field :steps, :map
    field :started_at, :utc_datetime
    field :changed_at, :utc_datetime
    field :finished_at, :utc_datetime
  end
end
