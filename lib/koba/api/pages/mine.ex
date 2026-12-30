defmodule Koba.Api.Pages.Mine do
  @moduledoc "What the API and MCP read of the pages People and Outbox. See `Koba.Api.Pages`."

  alias Koba.Api.Size
  alias Koba.Outbox.Queue
  alias Koba.{People, TrackerWrites}

  @doc "The page People: each person with the items, and the tickets in work without an assignee."
  def people(_fields) do
    report = People.report()

    summary = %{
      checked_at: report.checked_at,
      repositories: report.repositories,
      # With a problem, an empty list is not "nothing".
      problems: report.problems,
      complete: report.problems == [],
      checks: Enum.sort(report.checks),
      people:
        for group <- report.people do
          group
          |> Map.take(~w(name owner? new late in_work busy? looked_at)a)
          |> Map.put(:items, length(group.items))
        end
    }

    items =
      for group <- report.people, item <- group.items, do: Map.put(item, :person, group.name)

    {:ok, summary,
     [
       {"items", Size.part(items, &item/1)},
       {"unassigned", Size.part(report.unassigned, &item/1)}
     ]}
  end

  defp item(item) do
    item
    |> Map.take(~w(person kind repository number title url status updated_at)a)
    |> Map.put(:why, Enum.map(item.flags, &People.flag/1))
  end

  @doc "The page Outbox: the numbers, the oldest pending write, and the entries."
  def outbox(_fields) do
    summary = Queue.summary()

    {:ok,
     %{
       pending: summary.pending,
       claimed: summary.claimed,
       blocked: summary.blocked,
       conflicts: summary.conflict,
       delivered: summary.delivered,
       oldest_pending: summary.oldest && entry(summary.oldest)
     },
     [
       {"open", Size.part(Queue.list(~w(pending claimed blocked conflict)), &entry/1)},
       {"delivered", Size.part(Queue.list(~w(delivered ended), 100), &entry/1)}
     ]}
  end

  @doc "The page Missing fields: the newest run of each repository, and its changes."
  def fields(_fields) do
    runs =
      for repository <- Koba.Upkeep.Fill.repositories(),
          run <- Enum.take(Koba.Upkeep.Fill.runs(repository, 1), 1),
          do: run

    changes = for run <- runs, change <- run.changes, do: change

    {:ok,
     %{
       repositories: length(Koba.Upkeep.Fill.repositories()),
       runs:
         for run <- runs do
           run
           |> Map.take(~w(id repository state dry by_itself error started_at accepted_at)a)
           |> Map.put(:changes, length(run.changes))
         end
     },
     [
       {"changes",
        Size.part(
          changes,
          &Map.take(&1, ~w(id repository number title url field value sure state reason note)a)
        )}
     ]}
  end

  defp entry(write) do
    write
    |> Map.take(
      ~w(id kind repository ticket action state reason attempts revision expected inserted_at delivered_at)a
    )
    |> Map.put(:text, TrackerWrites.text(write))
  end
end
