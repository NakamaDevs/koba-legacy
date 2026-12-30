defmodule Koba.Tickets.Ticket do
  @moduledoc "An issue with its board status and its last finding."
  @enforce_keys [:number, :title, :url, :finding]
  defstruct [
    :number,
    :title,
    :url,
    :finding,
    :board_status,
    :assigned,
    :priority,
    :cycle,
    :due,
    :updated_at,
    # The account that made it and its kind as text, or nil in a read from before K69. See `Koba.Trusted`.
    :author,
    :author_kind,
    # The number and the accounts of the comments that Koba left out, or nil.
    :omitted,
    # The name of its project in Linear, or nil. With `labels`, it is from a read after #151.
    :project,
    labels: [],
    assignees: [],
    aliases: [],
    links: [],
    parts: [],
    # From its text, or nil in a read from before K55. See `Koba.Tickets.Criteria`.
    criteria: nil
  ]

  @type t :: %__MODULE__{}
end
