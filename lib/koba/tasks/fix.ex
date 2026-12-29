defmodule Koba.Tasks.Fix do
  @moduledoc """
  Queues the correction of a finding: makes the ticket from the finding, or takes the one that exists, and adds
  it to the queue of tickets. Two calls give one ticket and one line in the queue.

  The ticket goes only to a tracker of the repository of the finding. The log is in the ticket as cleaned data.
  """

  alias Koba.{Planner, Work}
  alias Koba.Planner.Source
  alias Koba.Tasks.Findings
  alias Koba.Work.Queue

  @doc """
  Gives `{:ok, map}` with the ticket and what was new, or `{:error, code, text}`. `repository` is necessary only
  for a finding that has none.
  """
  def run(id, repository \\ nil) do
    with {:ok, finding} <- finding(id),
         {:ok, plan, _} <- draft(finding, repository),
         {:ok, item, made?} <- ticket(plan),
         {:ok, queued?} <- queue(plan.repository, item) do
      {:ok,
       %{
         finding: finding.id,
         repository: plan.repository,
         number: item.number,
         url: item.url,
         ticket_made: made?,
         added_to_queue: queued?
       }}
    end
  end

  @doc "Makes only the draft, for a person who wants to read it first."
  def draft_only(id, repository \\ nil) do
    with {:ok, finding} <- finding(id),
         {:ok, plan, new} <- draft(finding, repository),
         do: {:ok, plan, new}
  end

  defp finding(id) do
    case Findings.get(id) do
      nil -> {:error, "not_found", "Koba does not know this finding."}
      finding -> {:ok, finding}
    end
  end

  defp draft(finding, repository) do
    case Source.draft(Findings.source(finding), repository) do
      {:error, text} -> {:error, "not_done", text}
      ok -> ok
    end
  end

  defp ticket(plan) do
    item = Source.item(plan)

    case item do
      nil ->
        {:error, "not_done", "The draft of this finding is gone. Close its plan, and try again."}

      %{state: state} when state in ["backlog", "todo"] ->
        {:ok, item, false}

      %{state: "draft"} ->
        create(plan, item)

      %{state: "writes"} ->
        {:error, "not_done", "Koba makes the ticket now. Try again in a moment."}

      %{error: error} ->
        {:error, "not_done", error || "Koba does not know if the tracker has the ticket."}
    end
  end

  defp create(plan, item) do
    case Source.target(plan) do
      nil ->
        {:error, "not_done", "The repository has no tracker in koba.json."}

      target ->
        case Planner.create(item, target, "todo") do
          :ok -> {:ok, Planner.item(item.id), true}
          {:error, text} -> {:error, "not_done", text}
        end
    end
  end

  # A ticket that had a run does not start again from here: two calls give one run.
  defp queue(repository, item) do
    ticket = %{repository: repository, number: item.number, title: item.title, aliases: []}

    cond do
      Work.of(Queue.waiting(), ticket) || Work.of(Work.active(), ticket) ->
        {:ok, false}

      Work.runs(repository, item.number) != [] ->
        {:ok, false}

      true ->
        case Queue.add(ticket, %{"due" => "today"}) do
          {:ok, _line} -> {:ok, true}
          # Another request was first.
          {:error, "This ticket is already in the queue"} -> {:ok, false}
          {:error, "An agent already works on this ticket"} -> {:ok, false}
          {:error, text} -> {:error, "not_done", text}
        end
    end
  end
end
