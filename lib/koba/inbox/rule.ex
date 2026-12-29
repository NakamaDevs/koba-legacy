defmodule Koba.Inbox.Rule do
  @moduledoc """
  The policy of the owner for the messages of one workspace: which ones go to which repository, and what
  Koba does there. Without a rule that matches, a message stays in the inbox. See #143.
  """
  use Ecto.Schema

  schema "inbox_rules" do
    field :workspace_id, :string
    # Nil is each source of the workspace.
    field :source_id, :integer
    # All of these words must be in the title or the text. Empty is each message.
    field :words, :string, default: ""
    # Empty is each sender.
    field :sender, :string, default: ""
    field :repository, :string

    # "ticket" makes the ticket, "draft" makes its draft, and "inbox" only proposes the repository.
    field :action, :string, default: "draft"
    field :inserted_at, :utc_datetime
  end
end
