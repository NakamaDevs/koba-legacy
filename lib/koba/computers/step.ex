defmodule Koba.Computers.Step do
  @moduledoc """
  One step of a ticket on another computer. The server has what it asked for, the last lines, and the
  result. The code, the transcript, and the keys stay on the computer.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "computer_steps" do
    field :computer_id, :binary_id
    # The name at the start, so the history stays readable after a removal.
    field :computer_name, :string
    field :repository, :string
    field :ticket, :string
    # The name of the clone on the computer, from its state.
    field :folder, :string
    field :branch, :string
    # The fixed name of the step, such as `checks`.
    field :step, :string
    # The words for a session of Claude, or nil for a program.
    field :text, :string

    # "sent" until the computer has it, "working", and then "done", "failed", "stopped", "lost" when the
    # connector started again during the step, or "refused" with the reason of the computer.
    field :state, :string, default: "sent"
    field :reason, :string
    field :status, :integer
    field :summary, :string
    field :commit, :string
    # What the step did outside: push, merge, release, deploy, or nil.
    field :action, :string
    field :lines, :string
    # The identifier of the result. The server uses each one one time.
    field :result, :string
    field :started_by, :string
    field :started_at, :utc_datetime_usec
    field :changed_at, :utc_datetime_usec
    field :finished_at, :utc_datetime_usec
  end
end
