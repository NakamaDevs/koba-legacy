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
    aliases: [],
    links: [],
    parts: []
  ]

  @type t :: %__MODULE__{}
end
