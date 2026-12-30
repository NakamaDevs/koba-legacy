defmodule Koba.Work.QueueLine do
  @moduledoc "A ticket or a release in the queue. See `docs/specs/k54-queue-of-tickets.md`."
  use Ecto.Schema

  schema "work_queue" do
    # "ticket", or "release" for a task of `Koba.Releases`
    field :kind, :string, default: "ticket"
    field :repository, :string
    # The number of the ticket. A release has "release" until it starts, and then "release-ID".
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
    # For a release, it is the identifier of its task.
    field :run_id, :binary_id
    # If a person started the run.
    field :by_hand, :boolean, default: false
    # Why it could not start, or how it ended.
    field :problem, :string
    field :failed_at, :utc_datetime_usec
    # The class of the failure, from `Koba.Work.Problem`. Nil in a line from before K126.
    field :failure, :string
    # The workspace that the line belongs to, from `Koba.Workspaces.Identity`. Nil in an old line.
    field :workspace_id, :string
    field :done_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    field :added_at, :utc_datetime_usec

    # A ticket that is set aside is out of the order of the queue: since when, why, at which step, and by
    # "page" or "program". `back` says that "Bring back" put it first. See `Koba.Work.Aside`.
    field :aside_at, :utc_datetime_usec
    field :aside_why, :string
    field :aside_step, :integer
    field :aside_by, :string
    field :back, :boolean, default: false
    # The task of a release, for the pages.
    field :release, :any, virtual: true
  end

  @doc """
  The change that gives an old line the ID of its workspace, or no change when the line has the ID or Koba
  cannot tell which workspace it is. Each write of a line adds it, so no old line needs a bulk change (#122).
  """
  def workspace(%__MODULE__{workspace_id: nil, repository: "" <> repository}) do
    root = Application.fetch_env!(:koba, :workspace)
    if id = Koba.Workspaces.Identity.id(root, repository), do: [workspace_id: id], else: []
  end

  def workspace(_line), do: []
end
