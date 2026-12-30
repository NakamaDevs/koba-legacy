defmodule Koba.Tickets.Issue do
  @moduledoc """
  One tracker issue, normalized. It has no tracker-specific field.

  `number` is an integer from GitHub and a text such as `"APP-7"` from Linear.
  `aliases` holds the numbers that the issue had before. `links` holds the
  addresses of the pull requests that the tracker links. `assigned` is `:me` for the
  person whose sign-in Koba uses, `:other`, `:nobody`, or nil when Koba does not know it.
  `priority` is from 1 (urgent) to 4 (low), or nil. `cycle` is the map of `Koba.Cycle`, and `due` a
  date as text, `"2026-12-31"`.
  """

  @type comment :: %{
          body: String.t(),
          url: String.t(),
          created_at: DateTime.t(),
          author: String.t() | nil,
          kind: atom()
        }
  @type t :: %__MODULE__{}

  @enforce_keys [:number, :title, :url, :created_at]
  defstruct [
    :number,
    :title,
    :url,
    :created_at,
    :board_status,
    :board_status_at,
    :type,
    :assigned,
    :priority,
    :cycle,
    :due,
    :updated_at,
    # The account that made the issue, and its kind: `:user` or `:app` of GitHub, `:member` of Linear, or
    # `:unknown`. See `Koba.Trusted`.
    :author,
    :author_kind,
    # The number and the accounts of the comments that `Koba.Trusted` left out, or nil without a list.
    :omitted,
    # The name of its project in Linear, or nil.
    :project,
    # The names of the assignees in the tracker.
    assignees: [],
    body: "",
    labels: [],
    aliases: [],
    links: [],
    comments: []
  ]
end
