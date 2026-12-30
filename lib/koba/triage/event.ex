defmodule Koba.Triage.Event do
  @moduledoc """
  One problem of a project, in one form for all sources. The fingerprint is the same for the same problem, so
  two sources give one event. See `Koba.Triage`.
  """
  use Ecto.Schema

  schema "triage_events" do
    field :repository, :string
    field :project, :string
    # "actions", "sentry", "check", or "issue"
    field :sources, {:array, :string}, default: []
    field :title, :string
    field :text, :string
    # The place in the code or in the workflow, when the source knows it.
    field :place, :string
    field :version, :string
    field :url, :string
    field :fingerprint, :string
    field :count, :integer, default: 1
    # A program gives it. The worst problem has the highest number.
    field :score, :integer, default: 0
    # "new", "triaged", "ticket", "known", or "ignored"
    field :state, :string, default: "new"
    field :triage, :map
    field :triaged_count, :integer
    field :triaged_at, :utc_datetime
    field :sessions, :integer, default: 0
    field :known_issue, :string
    field :commented_at, :utc_datetime
    field :first_at, :utc_datetime
    field :last_at, :utc_datetime
    # What only one run needs: the log, and the last good time.
    field :detail, :map, virtual: true, default: %{}
  end

  @doc "The key of the draft of this event for `Koba.Planner.Source`."
  def key(%{fingerprint: fingerprint}), do: "triage:" <> fingerprint

  @doc "The same text gives the same fingerprint, without its numbers, hashes, times, and paths."
  def fingerprint(repository, text) do
    words =
      text
      |> to_string()
      |> String.downcase()
      |> String.replace(~r/\e\[[0-9;?]*[a-z]/, "")
      |> String.replace(~r{https?://\S+}, " ")
      |> String.replace(~r{(?:[\w.-]*/)+[\w.-]+}, " ")
      |> String.replace(~r/\b[0-9a-f]{7,40}\b/, " ")
      |> String.replace(~r/\d+/, " ")
      |> String.replace(~r/[^a-z]+/, " ")
      |> String.split(" ", trim: true)
      |> Enum.take(40)
      |> Enum.join(" ")

    :crypto.hash(:sha256, [String.downcase(repository), 0, words])
    |> Base.encode16(case: :lower)
    |> binary_part(0, 24)
  end
end
