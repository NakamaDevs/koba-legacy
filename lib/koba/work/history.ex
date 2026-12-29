defmodule Koba.Work.History do
  @moduledoc """
  Rebuild a Jido session from recorded attempts. Keep the order of execution, even when a step repeats.
  Ticket results use a separate projection. Prompts, logs and file paths never enter the Jido thread.
  See K62 and K64.
  """
  import Ecto.Query
  alias Jido.{Session, Thread}
  alias Koba.Repo
  alias Koba.Tickets.Progress
  alias Koba.Work.{Artifacts, Attempt}

  @steps Map.new(Progress.steps())
  @failures ~w(failed returned base changes_needed stopped)
  @page 12

  def session(run, attempts) do
    entries =
      for attempt <- attempts, attempt.run_id == run.id do
        %{
          id: attempt.id,
          at: DateTime.to_unix(attempt.started_at, :millisecond),
          kind: "step",
          payload: %{
            "step" => attempt.step,
            "attempt" => attempt.attempt,
            "turn" => if(run.engine == "flow" and attempt.turn > 0, do: attempt.turn),
            "kind" => attempt.kind,
            "state" => attempt.state,
            "old" => attempt.old
          }
        }
      end

    session =
      Session.new(id: run.id, now: DateTime.to_unix(run.started_at, :millisecond))
      |> Session.append(entries)

    if run.finished_at, do: Session.close(session), else: session
  end

  def read([]), do: []

  def read(runs) do
    # Active runs first, then the latest. The ID keeps the pages stable when two runs start together.
    runs =
      Enum.sort_by(
        runs,
        &{&1.finished_at != nil, -DateTime.to_unix(&1.started_at, :microsecond), &1.id}
      )

    ids = Enum.map(runs, & &1.id)

    # One query across the ticket. Do not pull the terminal output or the full events into the LiveView.
    grouped =
      Repo.all(
        from a in Attempt,
          where: a.run_id in ^ids,
          order_by: a.position,
          select: %{
            id: a.id,
            run_id: a.run_id,
            step: a.step,
            attempt: a.attempt,
            turn: a.turn,
            kind: a.kind,
            state: a.state,
            old: a.old,
            started_at: a.started_at,
            finished_at: a.finished_at,
            handoff: a.handoff,
            proof: fragment("? - 'output'::text", a.proof)
          }
      )
      |> Enum.group_by(& &1.run_id)

    for {run, index} <- Enum.with_index(runs),
        attempts = Map.get(grouped, run.id, []),
        attempts != [],
        session = session(run, attempts),
        {entry, attempt} <- Enum.reverse(Enum.zip(Thread.to_list(session.thread), attempts)) do
      %{
        id: entry.id,
        run_id: session.id,
        sequence: entry.seq,
        run: length(runs) - index,
        step: entry.payload["step"],
        name: @steps[entry.payload["step"]] || "Step",
        attempt: entry.payload["attempt"],
        kind: entry.payload["kind"],
        state: entry.payload["state"],
        old: entry.payload["old"],
        turn: entry.payload["turn"],
        started_at: attempt.started_at,
        finished_at: attempt.finished_at,
        summary: Artifacts.clean((attempt.handoff || %{})["summary"]),
        items: Artifacts.items(run.repository, attempt)
      }
    end
  end

  @doc "The most recent recording from the same run. The selected issue supplies the run ID."
  def recording(repository, run_id) do
    Repo.all(
      from a in Attempt,
        where: a.run_id == ^run_id and a.state == "done" and not a.old,
        where: fragment("jsonb_typeof(?->'artifacts') = 'array'", a.handoff),
        order_by: [desc: a.position],
        select: %{
          id: a.id,
          run_id: a.run_id,
          step: a.step,
          handoff: a.handoff,
          proof: fragment("? - 'output'::text", a.proof)
        }
    )
    |> Enum.find_value(fn attempt ->
      recording_for(attempt, Artifacts.items(repository, attempt))
    end)
  end

  def recording([]), do: nil

  def recording([latest | _] = rows) do
    Enum.find_value(rows, fn row ->
      if row.run_id == latest.run_id && !row.old && row.state == "done",
        do: recording_for(row, row.items)
    end)
  end

  defp recording_for(attempt, items) do
    if item = Enum.find(items, &(&1.kind == "demo" && is_integer(&1[:media]))) do
      %{
        id: attempt.id,
        run_id: attempt.run_id,
        step: attempt.step,
        index: item.media,
        label: item.label
      }
    end
  end

  @doc "Read a bounded section. A deep link can select only an attempt of this ticket."
  def window(rows, params) do
    filter = if params["evidence"] in ~w(failures artifacts), do: params["evidence"], else: "all"

    entries =
      case filter do
        "failures" -> Enum.filter(rows, &failed?/1)
        "artifacts" -> Enum.filter(rows, &artifacts?/1)
        "all" -> rows
      end

    attempt = params["attempt"]
    run = params["run"]

    index =
      Enum.find_index(entries, fn entry ->
        (is_nil(attempt) or entry.id == attempt) and (is_nil(run) or entry.run_id == run)
      end)

    at = index || 0
    start = div(at, @page) * @page

    %{
      total: length(rows),
      failures: Enum.count(rows, &failed?/1),
      artifacts: Enum.count(rows, &artifacts?/1),
      filter: filter,
      selected: index && Enum.at(entries, index),
      tries: tries(rows, index && Enum.at(entries, index)),
      unavailable: (not is_nil(attempt) or not is_nil(run)) and is_nil(index),
      newer: if(at > 0, do: Enum.at(entries, at - 1)),
      older: Enum.at(entries, at + 1),
      next: Enum.at(entries, start + @page),
      previous: if(start > 0, do: Enum.at(entries, start - @page)),
      rows: Enum.slice(entries, start, @page)
    }
  end

  # A filter or a page can separate a failed try from its passing retry, so use all rows here.
  defp tries(_, nil), do: []

  defp tries(rows, selected) do
    case Enum.filter(rows, &(&1.run_id == selected.run_id and &1.step == selected.step)) do
      [_] ->
        []

      # Latest first. The selected try stays in the list when there are many.
      found ->
        at = Enum.find_index(found, &(&1.id == selected.id))
        found |> Enum.slice(max(0, at - div(@page, 2)), @page) |> Enum.reverse()
    end
  end

  defp failed?(row), do: row.state in @failures or Enum.any?(row.items, &(&1.status == "failed"))
  defp artifacts?(row), do: Enum.any?(row.items, &(&1.kind in Artifacts.kinds()))
end
