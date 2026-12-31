defmodule Koba.RunsReview.Group do
  @moduledoc """
  Something that repeats in the runs of the tickets. The key is the same when the same thing comes back, so one
  cause has one ticket. See `Koba.RunsReview`.
  """
  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  schema "run_groups" do
    # "failure" is the same failure in more than one attempt, "correction" is a correction without an effect,
    # "return" is a step that goes back in many tickets, and "waiting" is a run that does not start.
    field :kind, :string
    field :repository, :string
    field :step, :integer
    field :title, :string
    field :count, :integer, default: 0
    field :data, :map, default: %{}

    # "change", "unstable test", "repository", "koba", "computer", "owner decision", or "not known"
    field :cause, :string
    field :proof, :string
    field :sure, :string

    # The key of the first group of the same cause, when the judge said that this group has the cause of
    # another one. The groups with one cause key share one ticket.
    field :cause_key, :string

    # If the judge said that this cause makes the active runs wrong. Then Koba holds them between two steps
    # until the correction is done. `continued` has the runs that the owner continued before that. See
    # `Koba.RunsReview.Hold`.
    field :hold, :boolean, default: false
    field :continued, {:array, :string}, default: []

    # "found", "ticket", "owner" when only the owner can decide, "limit" when the day has no ticket left,
    # "helped", or "came_back" after a correction that did not help
    field :state, :string, default: "found"
    field :note, :string
    # The count at the last judgement and at the ticket.
    field :judged_count, :integer
    field :ticket_count, :integer
    field :ticketed_at, :utc_datetime
    field :measured_at, :utc_datetime
    field :first_at, :utc_datetime
    field :last_at, :utc_datetime
    field :updated_at, :utc_datetime
  end
end
