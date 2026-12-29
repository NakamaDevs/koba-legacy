defmodule Koba.Inbox.Item do
  @moduledoc """
  One message or finding as proposed work. It has the reference to its source and what a program read from
  it. The body stays in the source, so the original is private. See #143.
  """
  use Ecto.Schema

  schema "inbox_items" do
    field :workspace_id, :string
    belongs_to :source, Koba.Inbox.Source
    field :reference, :string
    # The same problem has the same fingerprint in one workspace.
    field :fingerprint, :string
    # The hash of the content, so that an edit changes the item and a second read changes nothing.
    field :version, :string
    field :title, :string
    field :owner, :string
    # "critical", "high", "medium", or "low"
    field :severity, :string, default: "low"
    field :deadline, :date
    field :repository, :string
    # "inbox", "proposed", "ticket", or "dismissed"
    field :state, :string, default: "inbox"
    # Why the item waits for the owner.
    field :reason, :string
    field :count, :integer, default: 1
    # The references of the related messages that did not get an item of their own.
    field :related, {:array, :string}, default: []
    field :first_at, :utc_datetime
    field :last_at, :utc_datetime
  end

  @doc "The key of the draft of this item for `Koba.Planner.Source`."
  def key(%{workspace_id: workspace, fingerprint: fingerprint}),
    do: "inbox:#{workspace}:#{fingerprint}"
end
