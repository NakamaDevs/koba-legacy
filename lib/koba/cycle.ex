defmodule Koba.Cycle do
  @moduledoc """
  The current cycle of a tracker, and the order of the tickets. See
  `docs/specs/k47-current-cycle-first.md`.

  The `cycle` of a ticket is a map with text keys, because it goes to the database. `"source"` is
  `"cycle"` (Linear), `"iteration"` or `"status"` (a board of GitHub), or nil, and then `"why"` has the
  reason. `"name"`, `"start"`, and `"end"` are the ones of the current cycle. `"own"` is the name of the
  cycle of the ticket, and `"current"` says if this is the current one.
  """

  alias Koba.Board

  @far ~D[9999-12-31]

  @doc """
  Puts `in_cycle` in each ticket: true, false, or nil when its tracker has no source for a cycle.

  A repository of GitHub, or a team of Linear, has a source when one of its tickets has it. An issue
  that is not on the board of its repository is then out of the cycle. When GitHub refuses the board of
  a ticket, nothing says if the ticket is in the cycle, so it also has nil.
  """
  def mark(tickets) do
    known = for ticket <- tickets, ticket.cycle["source"], into: MapSet.new(), do: tracker(ticket)

    for ticket <- tickets do
      known? = tracker(ticket) in known and ticket.cycle["why"] != "no_access"
      in_cycle = if known?, do: ticket.cycle["current"] == true
      Map.put(ticket, :in_cycle, in_cycle)
    end
  end

  defp tracker(%{number: number}) when is_binary(number),
    do: {:linear, number |> String.split("-") |> hd()}

  defp tracker(ticket), do: {:github, ticket.repository}

  @doc "The tickets of the current cycle and the important ones, or all."
  def show(tickets, :all), do: tickets
  def show(tickets, :current), do: Enum.filter(tickets, &(&1.in_cycle != false or important?(&1)))

  @doc "How many tickets the filter does not show. A ticket in two repositories is one."
  def hidden(tickets, show) do
    all = Enum.uniq_by(tickets, & &1.url)
    length(all) - length(show(all, show))
  end

  # These stay on the page, also out of the cycle.
  defp important?(ticket), do: reason(ticket) in [:answer, :agent]

  @doc "Why a ticket out of the cycle is on the page."
  def reason(ticket) do
    cond do
      ticket.finding.state == :waiting_answer -> :answer
      agent?(ticket.finding) -> :agent
      ticket.work != [] -> :local
      Board.idle?(ticket) or ticket.step == nil -> :not_started
      true -> :started
    end
  end

  defp agent?(%{state: :done}), do: false
  defp agent?(finding), do: String.starts_with?(finding.rule, "agent_")

  @doc "The tickets by priority and then by date, or by date first. The ones that are done are last."
  def sort(tickets, order) do
    Enum.sort_by(tickets, fn ticket ->
      {ticket.finding.state == :done, place(ticket, order), newest(ticket.updated_at),
       Board.order(ticket.number), ticket.repository}
    end)
  end

  @doc """
  The order of "Waiting for you": its groups of `Koba.Board` stay, and in each group the longest wait
  is first when the priority and the date are the same.
  """
  def sort_waiting(tickets, order) do
    Enum.sort_by(tickets, fn ticket ->
      {Board.rank(ticket.whose), place(ticket, order), DateTime.to_unix(ticket.finding.since)}
    end)
  end

  defp place(ticket, order) do
    priority = ticket.priority || 5
    date = Date.to_gregorian_days(ticket.due || @far)
    if order == :date, do: {date, priority}, else: {priority, date}
  end

  defp newest(nil), do: 0
  defp newest(time), do: -DateTime.to_unix(time)

  @doc "Each source once, with the repositories that use it."
  def sources(tickets) do
    tickets
    |> Enum.group_by(&source/1, & &1.repository)
    |> Enum.map(fn {source, names} -> %{source: source, repositories: Enum.uniq(names)} end)
    |> Enum.sort_by(&{&1.source["source"] == nil, inspect(&1.source)})
  end

  # An issue without a board says nothing about the cycle of its repository when others have one.
  defp source(%{cycle: %{"source" => nil}, in_cycle: in_cycle}) when in_cycle != nil,
    do: %{"source" => "status"}

  defp source(%{cycle: nil}), do: %{"source" => nil, "why" => "not_read"}
  defp source(ticket), do: Map.take(ticket.cycle, ~w(source name start end why))

  @doc """
  One line for each repository of a board with agents: its cycles, its tickets by state, and what waits
  for the owner. Something that waits is first, and then the best ticket in this order.
  """
  def projects(board, show, order) do
    tickets = Enum.group_by(board.tickets, & &1.repository)

    board.repositories
    |> Enum.filter(&(&1.open > 0))
    |> Enum.map(fn repository ->
      all = tickets[repository.name]
      shown = all |> show(show) |> sort(order)
      waiting = Enum.count(shown, &(&1.finding.waiting_for == :person))

      Map.merge(repository, %{
        sources: all |> sources() |> Enum.map(& &1.source),
        shown: length(shown),
        started: Enum.count(shown, &(not Board.idle?(&1))),
        states: shown |> Enum.frequencies_by(& &1.finding.state) |> Enum.sort_by(&(-elem(&1, 1))),
        waiting: waiting,
        waiting_outside: repository.waiting - waiting,
        planned?: Enum.any?(all, &(&1.in_cycle == true)),
        first: shown |> List.first() |> then(&(&1 && place(&1, order)))
      })
    end)
    |> Enum.sort_by(&{&1.waiting == 0, &1.first || {99, 0}, &1.name})
  end
end
