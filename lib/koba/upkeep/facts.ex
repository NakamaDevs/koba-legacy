defmodule Koba.Upkeep.Facts do
  @moduledoc """
  What Git and the pull requests say about each open item: how far its work is, and when somebody last worked
  on it. The board says nothing here. See decisions 15 and 16 of `docs/specs/k44-keep-the-board-current.md`.
  """

  alias Koba.{Pulls, Work, Workspace}
  alias Koba.Tickets.Ticket
  alias Koba.Workspace.Local

  @doc """
  The facts by number: `:state` is `in_production`, `on_main`, `started`, or nil, `:active?` says that an agent of
  Koba works on the item, and `:at` is its last activity. Only an item that can be stale has `:at`.
  """
  def new(source, rules) do
    repository = source.repository
    names = for pull <- open_pulls(source), key <- Pulls.keys(pull), do: {key, pull}
    named = Enum.group_by(names, &elem(&1, 0), &elem(&1, 1))
    tickets = Map.new(tickets(source), &{&1.number, &1})
    active = Work.active()
    clone = Workspace.clone(repository)
    stale = (rules["stale"] || %{})["from"] || []

    Map.new(source.items, fn item ->
      number = item["number"]
      ticket = tickets[number] || %{work: [], pulls: [], place: nil}
      pulls = named[String.downcase("#{repository}##{number}")] || []
      active? = is_map_key(active, {String.downcase(repository), to_string(number)})

      {number,
       %{
         state: state(item, ticket, pulls),
         active?: active?,
         at: if(item["status"] in stale and not active?, do: activity(item, ticket, pulls, clone))
       }}
    end)
  end

  defp open_pulls(source) do
    for %{"kind" => "pull"} = item <- source.items,
        do: Map.put(item, "repository", source.repository)
  end

  # `Koba.Workspace.with_progress/4` knows tickets, so a pull request has only its own facts.
  defp tickets(source) do
    tickets =
      for %{"kind" => "issue"} = item <- source.items,
          do: %Ticket{
            number: item["number"],
            title: item["title"],
            url: item["url"],
            finding: nil
          }

    Workspace.with_progress(source.repository, tickets)
  end

  # The farthest state wins.
  defp state(item, ticket, pulls) do
    cond do
      match?(%{kind: :production}, ticket.place) -> "in_production"
      match?(%{kind: :main}, ticket.place) -> "on_main"
      item["kind"] == "pull" or pulls != [] or ticket.place != nil -> "started"
      Enum.any?(ticket.work, &(&1["commits"] + &1["changes"] > 0)) -> "started"
      Enum.any?(ticket.pulls, &(&1.state in [:open, :draft, :stuck])) -> "started"
      true -> nil
    end
  end

  # The general time of GitHub does not count, because a milestone of Koba changes it.
  defp activity(item, ticket, pulls, clone) do
    git = clone && Local.worked_at(clone, item["number"], ticket.work)
    merged = for %{state: :merged, at: at} <- ticket.pulls, do: at

    [item | pulls]
    |> Enum.flat_map(&[&1["created_at"], &1["commented_at"], &1["committed_at"]])
    |> Enum.concat([item["status_at"]])
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&time/1)
    |> Enum.concat(if(git, do: [git | merged], else: merged))
    |> Enum.max(DateTime)
  end

  defp time(text) do
    {:ok, time, _} = DateTime.from_iso8601(text)
    time
  end
end
