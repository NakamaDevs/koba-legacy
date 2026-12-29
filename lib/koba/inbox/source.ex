defmodule Koba.Inbox.Source do
  @moduledoc """
  A place that Koba reads for one workspace: a tracker, a channel of Slack, a mailbox, or a project of a
  monitoring service. The row has the name of the variable with the key, and never the key. See #143.
  """
  use Ecto.Schema

  schema "inbox_sources" do
    field :workspace_id, :string
    # "tracker", "slack", "mail", or "monitoring"
    field :kind, :string
    field :name, :string

    # tracker: repository. slack: channel. mail: address and account. monitoring: organization and project.
    field :settings, :map, default: %{}
    field :secret_name, :string
    # "on", "off", or "revoked"
    field :state, :string, default: "on"
    field :error, :string
    field :read_at, :utc_datetime
    field :inserted_at, :utc_datetime
  end
end
