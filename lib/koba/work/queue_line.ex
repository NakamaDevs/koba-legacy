defmodule Koba.Work.QueueLine do
  @moduledoc "A ticket in the queue. See `docs/specs/k54-queue-of-tickets.md`."
  use Ecto.Schema

  schema "work_queue" do
    field :repository, :string
    field :number, :string
    field :title, :string
    field :position, :integer
    # "today", "week", or "later"
    field :due, :string, default: "today"
    # The number of a ticket in the same repository that must be done before.
    field :after, :string
    # The fields of the form that starts an agent.
    field :options, :map, default: %{}

    # The queue saves the identifier before it starts the run, so the run can be missing for a moment.
    field :run_id, :binary_id
    # If a person started the run.
    field :by_hand, :boolean, default: false
    # Why it could not start.
    field :problem, :string
    field :failed_at, :utc_datetime_usec
    field :done_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    field :added_at, :utc_datetime_usec
  end
end
