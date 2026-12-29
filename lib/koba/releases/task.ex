defmodule Koba.Releases.Task do
  @moduledoc """
  A release task: a line of the queue without a ticket. See `docs/specs/k86-release-in-the-queue.md`.

  `parts` has a map for each part that started or ended, by its name: `state` ("works", "done", "failed", or
  "not_needed"), `n`, the number of its folder, `started_at`, `finished_at`, and `text`.
  """
  use Ecto.Schema

  alias Koba.Work.Run

  @parts [
    {"version", "Version"},
    {"check", "Check"},
    {"build", "Build"},
    {"push", "Push"},
    {"publish", "Release on GitHub"},
    {"local", "Local update"}
  ]
  @heavy ~w(check build)

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "work_releases" do
    field :line_id, :integer
    field :repository, :string
    # "waits", "works", "failed", "done", "nothing", "removed", or "replaced" by a newer release
    field :state, :string, default: "waits"
    field :automatic, :boolean, default: false
    # From the first part until the end or a failure, no other release of the repository works.
    field :holds, :boolean, default: false
    # The commit of the default branch, and the version commit after it.
    field :base, :string
    field :commit, :string
    field :version, :string
    field :notes, :string
    field :commands, :map, default: %{}
    field :parts, :map, default: %{}
    # The default branch at a failure. The automatic mode waits for another commit.
    field :failed_commit, :string
    # How many times a push of a person was first.
    field :starts, :integer, default: 0
    # The session in Rex with the tabs of the parts.
    field :session, :string
    field :message, :string
    # Since when Check or Build waits for a place of the computer.
    field :queued_at, :utc_datetime_usec
    field :added_at, :utc_datetime_usec
    field :started_at, :utc_datetime_usec
    field :finished_at, :utc_datetime_usec
  end

  @doc "The names of the parts in their order."
  def parts, do: Enum.map(@parts, &elem(&1, 0))
  def title(part), do: @parts |> List.keyfind(part, 0) |> elem(1)
  def heavy?(part), do: part in @heavy

  def state(task, part), do: get_in(task.parts, [part, "state"]) || "waits"

  @doc "The first part that did not end well, or nil."
  def next(task), do: Enum.find(parts(), &(state(task, &1) not in ~w(done not_needed)))

  @doc "If the commit, the tag, and the release on GitHub are public."
  def published?(task), do: state(task, "publish") == "done"

  @doc "The task as `Koba.Work.Heavy` counts it. It works on this computer, so it has no server."
  def run(task),
    do: %Run{
      id: task.id,
      repository: task.repository,
      number: "release",
      server: nil,
      queued_at: task.queued_at
    }
end
