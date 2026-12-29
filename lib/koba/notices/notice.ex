defmodule Koba.Notices.Notice do
  @moduledoc "One notification that Koba keeps. See `docs/specs/k49-notifications-and-discord.md`."
  use Ecto.Schema

  schema "notices" do
    # The same event has the same key.
    field :key, :string
    # "question", "failed", "person", "done", "review", "warning", or "computer"
    field :kind, :string
    # "Agent", "Task", or "Computer"
    field :source, :string
    field :title, :string
    field :text, :string
    # The place in Koba where the owner can act.
    field :path, :string
    # "new", "seen", or "done"
    field :state, :string, default: "new"
    field :count, :integer, default: 1
    # The identifier of the attempt, the warning, or the computer.
    field :subject, :string
    field :repository, :string
    field :number, :string
    field :run_id, :binary_id
    # The workspace of the run. Nil for a notification without a run, or from before K122.
    field :workspace_id, :string
    # If the run has tabs in Rex.
    field :rex, :boolean, default: false
    # If the owner had Discord on for the repository when this occurred.
    field :discord, :boolean, default: false
    belongs_to :message, Koba.Notices.Message
    belongs_to :answer, Koba.Notices.Message
    field :first_at, :utc_datetime
    field :last_at, :utc_datetime
    # The cause is gone. The owner can also mark a notification as done before that.
    field :settled_at, :utc_datetime
    field :done_at, :utc_datetime
  end
end
