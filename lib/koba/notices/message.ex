defmodule Koba.Notices.Message do
  @moduledoc "One message to Discord. Its text and its key are here before Koba sends it."
  use Ecto.Schema

  schema "notice_messages" do
    # "stop", or "answer" when the owner has nothing to do any more
    field :kind, :string
    # Nil when koba.json has no thread for it.
    field :thread, :string
    field :text, :string
    # Oshaberi sends a key one time.
    field :key, :string
    # "waiting", "delivered", "failed", or "dropped"
    field :state, :string, default: "waiting"
    # It is possible that the message arrived.
    field :unsure, :boolean, default: false
    field :tries, :integer, default: 0
    field :error, :string
    field :next_at, :utc_datetime
    field :delivered_at, :utc_datetime
  end
end
