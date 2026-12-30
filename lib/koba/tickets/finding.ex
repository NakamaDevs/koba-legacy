defmodule Koba.Tickets.Finding do
  @moduledoc """
  The state of a ticket and the evidence for it.

  `since` is the date of the evidence, not the date of the read.
  """

  @states [
    :new,
    :clarifying,
    :waiting_answer,
    :building,
    :verifying,
    :releasing,
    :accepting,
    # The run did all its steps, and a criterion of the ticket has no proof.
    :run_ended_ticket_open,
    :blocked,
    :stale,
    :done,
    :unknown
  ]
  @waits [:person, :agent, :check, :release, :deploy, :issue, :external]

  @type t :: %__MODULE__{}

  @enforce_keys [:state, :rule]
  defstruct [
    :state,
    :rule,
    :quote,
    :source_url,
    :since,
    :waiting_for,
    missing_releases: []
  ]

  def states, do: @states
  def waits, do: @waits

  @doc """
  What a state means for a person. The state `:accepting` has three cases, and each one has its own text
  and its own color (#75). Each other state is its own kind.
  """
  def kind(%{state: :accepting, waiting_for: :person}), do: :to_test
  def kind(%{state: :accepting, waiting_for: :check}), do: :checking
  def kind(%{state: :accepting}), do: :to_close
  def kind(%{state: state}), do: state

  @doc """
  Says in plain words who must do what. The pages, the API, and the messages use this text. No page
  shows the name of a state (#75), so each state has its words here, and only here.
  """
  def text(%{state: _} = finding), do: finding |> kind() |> text()
  def text(:to_test), do: "Ready for you to test"
  def text(:checking), do: "Checking the release"
  def text(:to_close), do: "Done, ready to close"
  def text(:accepting), do: "In acceptance"
  def text(:waiting_answer), do: "Needs your answer"
  def text(:run_ended_ticket_open), do: "run ended, ticket open"
  def text(:new), do: "Not started"
  def text(:clarifying), do: "Defining scope"
  def text(:building), do: "Building"
  def text(:verifying), do: "Running tests"
  def text(:releasing), do: "Releasing"
  def text(:blocked), do: "Work blocked"
  def text(:stale), do: "No recent activity"
  def text(:done), do: "Done"
  def text(:unknown), do: "No recent result"
  def text(nil), do: ""
  def text(state), do: state |> to_string() |> String.replace("_", " ")

  @doc "If the next action is of the owner: a test, an answer, or another action of a person."
  def for_owner?(%{state: :done}), do: false

  def for_owner?(%{state: state, waiting_for: wait}),
    do: wait == :person or state == :waiting_answer
end
