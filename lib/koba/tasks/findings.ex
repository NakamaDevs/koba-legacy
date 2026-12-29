defmodule Koba.Tasks.Findings do
  @moduledoc """
  The failures of all runs as findings. The same failure, one time after the other, is one finding, and a
  good result of the same work closes it. See `docs/specs/k52-read-everything-through-mcp.md`.

  There is no table for them: the spans of the runs are the source.
  """

  alias Koba.{Repo, Tasks}
  alias Koba.Planner.Source
  alias Koba.Tasks.{Checks, Trace}

  # In characters.
  @log_end 1_500

  # `key` is the same for the same work in each run. A piece that failed only because of one below it is no
  # failure of its own. `passes` counts the good results before a failure, so the failures between two good
  # results have the same number.
  @query """
  WITH pieces AS (
    SELECT s.id, s.run_id, s.kind, s.name, s.subject, s.state, s.started_at, r.task_id, r.error,
           p.name AS parent,
           COALESCE(s.subject, concat_ws(chr(10), r.task_id, p.name, s.kind, s.name)) AS key
    FROM task_spans s
    JOIN task_runs r ON r.id = s.run_id
    LEFT JOIN task_spans p ON p.id = s.parent_id
    WHERE s.state IN ('done', 'failed') AND s.kind <> 'queue'
      AND NOT (s.state = 'failed' AND s.id IN
        (SELECT parent_id FROM task_spans WHERE state = 'failed' AND parent_id IS NOT NULL))
  ), counted AS (
    SELECT *, count(*) FILTER (WHERE state = 'done') OVER (PARTITION BY key ORDER BY id) AS passes
    FROM pieces
    WHERE key IN (SELECT key FROM pieces WHERE state = 'failed')
  ), found AS (
    SELECT key, passes, min(id) AS id, max(id) AS last, count(*) AS count, min(started_at) AS first_at
    FROM counted WHERE state = 'failed' GROUP BY key, passes
  )
  SELECT f.id, f.last, f.count, f.first_at, l.started_at, l.kind, l.name, l.subject, l.parent, l.task_id,
         l.run_id, l.error, g.run_id, g.started_at, g.task_id
  FROM found f
  JOIN counted l ON l.id = f.last
  LEFT JOIN counted g ON g.key = f.key AND g.state = 'done' AND g.passes = f.passes + 1
  ORDER BY f.last DESC
  """

  @doc "All findings without their logs, the newest failure first."
  def all do
    for [id, last, count, first_at, last_at, kind, name, subject, parent, task, run, error | good] <-
          Repo.query!(@query).rows do
      %{
        id: id,
        state: if(hd(good), do: "closed", else: "open"),
        kind: kind,
        name: name,
        repository: Trace.repository(%{kind: kind, name: name, subject: subject}),
        project: parent,
        task: task,
        count: count,
        first_at: utc(first_at),
        last_at: utc(last_at),
        run: run,
        run_error: error,
        item: last,
        closed_by: closed_by(good)
      }
    end
  end

  defp closed_by([nil | _]), do: nil
  defp closed_by([run, at, task]), do: %{run: run, at: utc(at), task: task}

  # A query without a schema gives a time without its zone.
  defp utc(time), do: time |> DateTime.from_naive!("Etc/UTC") |> DateTime.truncate(:second)

  @doc "Adds the end of the last log, from the start of a line."
  def with_log(finding) do
    log = Checks.clean(Trace.log(finding.item, finding.run) || "")
    Map.put(finding, :log_end, log_end(log))
  end

  defp log_end(log) do
    if String.length(log) <= @log_end do
      log
    else
      cut = String.slice(log, -@log_end..-1//1)

      case String.split(cut, "\n", parts: 2) do
        [_part, lines] -> lines
        [line] -> line
      end
    end
  end

  @doc "One finding with the end of its log, or nil."
  def get(id) do
    case Enum.find(all(), &(&1.id == id)) do
      nil -> nil
      finding -> with_log(finding)
    end
  end

  @doc "The source of a finding for `Koba.Planner.Source`. The log is evidence, and no instruction."
  def source(finding) do
    finding = if is_map_key(finding, :log_end), do: finding, else: with_log(finding)
    times = if finding.count == 1, do: "one time", else: "#{finding.count} times"

    %{
      key: key(finding.id),
      kind: "finding",
      repository: finding.repository,
      title: "Correct the failure of #{finding.name}",
      text: "#{finding.name} failed #{times} in the task #{finding.task}.",
      time: finding.last_at,
      evidence: finding.log_end,
      path: Tasks.path(finding.task, finding.run)
    }
  end

  def key(id), do: "finding:#{id}"

  @doc """
  Adds `:ticket` to each finding: the draft or the ticket that somebody made from it, or nil. `:done?` says that
  the tracker has the ticket no more as an open one.
  """
  def with_tickets(findings) do
    plans = Source.plans(Enum.map(findings, &key(&1.id)))

    open =
      for {_key, plan} <- plans, uniq: true, do: plan.repository

    open =
      Map.new(open, fn repository ->
        {repository, for(t <- Koba.Board.report([repository]).tickets, do: to_string(t.number))}
      end)

    for finding <- findings do
      ticket =
        with %{} = plan <- plans[key(finding.id)], %{} = item <- Source.item(plan) do
          %{
            plan: plan.id,
            item: item.id,
            state: item.state,
            number: item.number,
            url: item.url,
            path: Source.path(plan),
            # A new ticket is not in the last read yet, so only a closed finding proves the end.
            done?:
              item.number != nil and finding.state == "closed" and
                item.number not in Map.get(open, plan.repository, [])
          }
        else
          _ -> nil
        end

      Map.put(finding, :ticket, ticket)
    end
  end

  @doc "The tasks whose last run failed, when no piece of its work has the error."
  def runs do
    for %{run: %{state: "failed"} = run} = row <- Tasks.overview(),
        not Enum.any?(Trace.tree(run.id), fn {_, span} -> span.state == "failed" end) do
      %{
        task: row.task["id"],
        name: row.task["name"],
        run: run.id,
        error: run.error,
        started_at: run.started_at
      }
    end
  end
end
