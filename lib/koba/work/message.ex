defmodule Koba.Work.Message do
  @moduledoc "Words of the owner to an agent. See `Koba.Work.Messages`."
  use Ecto.Schema

  schema "work_messages" do
    belongs_to :run, Koba.Work.Run, type: :binary_id
    field :text, :string
    # The step that the owner selected with these words.
    field :step, :integer

    # "saved" when Koba has the words, "got" when the agent has them, "answered" when the agent wrote
    # something after it, or "failed"
    field :state, :string, default: "saved"
    field :problem, :string
    # "owner" for the page and the tab, "program" for the command, the API, and MCP, or "koba"
    field :author, :string, default: "owner"
    # "after" the current command, or "interrupt"
    field :way, :string, default: "after"
    # The attempt that worked when the message came. Nil is a message for a new session.
    field :attempt_id, :binary_id
    # The name that `claude.pl` gave to a line of the tab.
    field :key, :string
    # The step of the next session, for a message that its own step did not take.
    field :moved_to, :integer
    field :saved_at, :utc_datetime_usec
    field :got_at, :utc_datetime_usec
    field :answered_at, :utc_datetime_usec
  end
end
