defmodule Koba.Notices.Reply do
  @moduledoc "One message of the owner in a thread of Discord that Koba read as an answer. See #104."
  use Ecto.Schema

  schema "notice_replies" do
    field :thread, :string
    # The identifier of the message in Discord. It is unique, so one message answers one time.
    field :message, :string
    field :question_id, :integer
    # "answered", or the code of the refusal.
    field :result, :string
    field :at, :utc_datetime
  end
end
