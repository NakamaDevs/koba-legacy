defmodule Koba.Delivery.Visit do
  @moduledoc """
  The last visit of the owner on Home, and what changed since then (#128, #120).

  Koba has one owner, so one row has the two times. `seen_at` is the last time that Home was open.
  `previous_at` is the end of the visit before this one, and Home shows the changes since that time. A
  visit ends when Home was closed for `@pause` seconds. So a reload does not hide the changes, and after
  48 hours without a visit the mark is still the true time of the last visit.

  A page load only reads the database. It calls no tracker, and it starts no agent.
  """
  use Ecto.Schema

  import Ecto.Query, only: [from: 2]
  alias Koba.Repo
  alias Koba.Work.{Artifacts, Attempt, Run}

  # Seconds without Home that make a new visit.
  @pause 30 * 60
  @repair ~w(failed returned base changes_needed)
  @row 1

  schema "home_visits" do
    field :seen_at, :utc_datetime
    field :previous_at, :utc_datetime
  end

  @doc """
  Saves that Home is open now. Gives the time since when Home shows the changes, or nil on the first
  visit. An error of the database gives nil, because the page must open without this mark.
  """
  def open(now \\ DateTime.utc_now(:second)) do
    case Repo.get(__MODULE__, @row) do
      nil ->
        Repo.insert!(%__MODULE__{id: @row, seen_at: now}, on_conflict: :nothing)
        nil

      visit ->
        visit |> Ecto.Changeset.change(next(visit, now)) |> Repo.update!()
        since(visit, now)
    end
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError, Ecto.StaleEntryError] -> nil
  end

  @doc """
  Since when the changes count now, for a reader that is not Home (the API, MCP, `koba page home`). It
  saves nothing, so a read by a program never ends the visit of the owner. Without a visit, it gives nil.
  """
  def mark(now \\ DateTime.utc_now(:second)) do
    case Repo.get(__MODULE__, @row) do
      nil -> nil
      visit -> since(visit, now)
    end
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] -> nil
  end

  @doc "Saves that Home is still open, so the next visit starts after its real end."
  def still_open(now \\ DateTime.utc_now(:second)) do
    Repo.update_all(from(v in __MODULE__, where: v.id == @row), set: [seen_at: now])
    :ok
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] -> :ok
  end

  @doc "The changes of a visit: the new times. Only a visit after a pause moves `previous_at`."
  def next(visit, now) do
    if new_visit?(visit, now),
      do: [previous_at: visit.seen_at, seen_at: now],
      else: [seen_at: now]
  end

  @doc "Since when the changes count for a visit at `now`."
  def since(visit, now),
    do: if(new_visit?(visit, now), do: visit.seen_at, else: visit.previous_at)

  defp new_visit?(visit, now), do: DateTime.diff(now, visit.seen_at) >= @pause

  @doc """
  What changed in these repositories since `since`, one line for each ticket, the newest first. A line
  is `:verified` when its newest step ended with its evidence, `:done` when the run ended all steps, and
  `:repair` when Koba corrects a step that failed. Without a time, there is nothing.
  """
  def changes(_repositories, nil), do: %{since: nil, rows: [], counts: %{}}
  def changes([], since), do: %{since: since, rows: [], counts: %{}}

  def changes(repositories, since) do
    names = Enum.map(repositories, &String.downcase/1)
    states = ["done" | @repair]

    rows =
      Repo.all(
        from a in Attempt,
          join: r in Run,
          on: a.run_id == r.id,
          where:
            fragment("lower(?)", r.repository) in ^names and not a.old and
              a.finished_at > ^since and a.state in ^states,
          distinct: [fragment("lower(?)", r.repository), r.number],
          # Ecto puts the fields of `distinct` first in the order.
          order_by: [desc: a.finished_at, desc: a.position],
          select: %{
            repository: r.repository,
            number: r.number,
            title: r.title,
            run: r.id,
            attempt: a.id,
            step: a.step,
            state: a.state,
            run_state: r.state,
            run_step: r.step,
            finished_at: a.finished_at,
            summary: fragment("left(?->>'summary', 300)", a.handoff)
          }
      )
      |> Enum.map(&row/1)
      |> Enum.sort_by(& &1.finished_at, {:desc, DateTime})

    %{since: since, rows: rows, counts: Enum.frequencies_by(rows, & &1.kind)}
  end

  defp row(row) do
    number = Koba.Api.Answer.number(row.number)

    row
    |> Map.merge(%{
      number: number,
      item: "#{row.repository}/#{number}",
      summary: Artifacts.clean(row.summary),
      kind: kind(row)
    })
  end

  defp kind(%{state: state}) when state in @repair, do: :repair
  defp kind(%{run_state: "waits", run_step: 20, step: 20}), do: :done
  defp kind(_row), do: :verified

  @doc "The text of a kind of change, for the page and the API."
  def text(:verified), do: "Verified"
  def text(:done), do: "Done"
  def text(:repair), do: "Koba repairs it"
end
