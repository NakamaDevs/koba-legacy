defmodule Koba.Triage.Sources do
  @moduledoc """
  Reads the problems of all repositories of `koba.json` for `Koba.Triage`. Each one becomes a map in the form of
  `Koba.Triage.Event`. The sources only read.

  - "actions": a workflow of GitHub Actions whose newest run on the default branch failed.
  - "check": an open finding of a check that a task of Koba ran.
  - "issue": an open ticket without a priority, an assignee, or a status, from an account that is input.
  - "sentry": an open error of Sentry, when Koba has a token for it. See `Koba.Triage.Sentry`.
  """

  alias Koba.{Board, Config, Trusted, Workspace}
  alias Koba.Tasks.{Checks, Findings}
  alias Koba.Triage.{Event, GitHub, Sentry}

  # The newest runs of a repository that Koba reads.
  @runs 40
  # In characters.
  @log 4_000

  @doc "All problems now, and the sources that gave an error: `{events, errors}`."
  def all(config \\ Workspace.config()) do
    repositories = for entry <- config["repositories"], do: entry["repository"]

    {actions, errors} =
      repositories
      |> Task.async_stream(&actions(&1, config),
        max_concurrency: 4,
        timeout: 60_000,
        on_timeout: :kill_task
      )
      |> Enum.zip(repositories)
      |> Enum.reduce({[], []}, fn
        {{:ok, {:ok, events}}, _name}, {all, errors} -> {all ++ events, errors}
        {{:ok, {:error, text}}, name}, {all, errors} -> {all, ["#{name}: #{text}" | errors]}
        {_, name}, {all, errors} -> {all, ["#{name}: GitHub gave no answer in time" | errors]}
      end)

    {sentry, sentry_errors} = Sentry.events(config)

    {actions ++ sentry ++ checks(config) ++ issues(config, repositories),
     Enum.reverse(errors) ++ sentry_errors}
  end

  @doc "The failed workflows of the default branch of a repository."
  def actions(repository, config) do
    with {:ok, branch} <- branch(repository, config),
         {:ok, %{"workflow_runs" => runs}} <-
           GitHub.get("/repos/#{repository}/actions/runs", branch: branch, per_page: @runs) do
      events =
        runs
        |> Enum.filter(&(&1["status"] == "completed"))
        |> Enum.group_by(& &1["workflow_id"])
        |> Enum.flat_map(fn {_id, runs} -> workflow(repository, branch, runs) end)

      {:ok, events}
    else
      {:ok, _} -> {:error, "GitHub gave an answer that Koba does not know"}
      error -> error
    end
  end

  defp branch(repository, config) do
    case Config.default_branch(config, repository) do
      nil ->
        with {:ok, %{"default_branch" => branch}} <- GitHub.get("/repos/#{repository}", []),
             do: {:ok, branch}

      branch ->
        {:ok, branch}
    end
  end

  # The runs are the newest first. The failures before the last good run are one problem.
  defp workflow(repository, branch, [%{"conclusion" => conclusion} = newest | _] = runs)
       when conclusion in ["failure", "timed_out", "startup_failure"] do
    failed = Enum.take_while(runs, &(&1["conclusion"] != "success"))
    good = Enum.find(runs, &(&1["conclusion"] == "success"))
    {step, log} = failed_job(repository, newest["id"])
    name = newest["name"] || "A workflow"
    title = "#{name} fails on #{branch} in GitHub Actions"

    [
      %{
        repository: repository,
        source: "actions",
        title: title,
        text: Enum.join(Enum.reject([title, step, signature(log)], &is_nil/1), "\n"),
        place: newest["path"],
        version: newest["head_sha"] && String.slice(newest["head_sha"], 0, 12),
        url: newest["html_url"],
        count: length(failed),
        first_at: time(List.last(failed)["run_started_at"] || List.last(failed)["created_at"]),
        last_at: time(newest["updated_at"] || newest["created_at"]),
        fingerprint: Event.fingerprint(repository, signature(log) || "#{name} #{step}"),
        detail: %{
          log: log,
          good_at: good && good["updated_at"],
          good_sha: good && good["head_sha"]
        }
      }
    ]
  end

  defp workflow(_repository, _branch, _runs), do: []

  # The first failed job, its failed step, and the end of its log. The log needs more access, so it can be missing.
  defp failed_job(repository, run) do
    with {:ok, %{"jobs" => jobs}} <-
           GitHub.get("/repos/#{repository}/actions/runs/#{run}/jobs", per_page: 50),
         %{} = job <- Enum.find(jobs, &(&1["conclusion"] == "failure")) do
      step = Enum.find(job["steps"] || [], &(&1["conclusion"] == "failure"))
      name = Enum.join(Enum.reject([job["name"], step && step["name"]], &is_nil/1), ": ")

      log =
        case GitHub.text("/repos/#{repository}/actions/jobs/#{job["id"]}/logs") do
          {:ok, text} -> text |> Checks.clean() |> String.slice(-@log..-1//1)
          _ -> nil
        end

      {name, log}
    else
      _ -> {nil, nil}
    end
  end

  @doc "The open findings of the checks that the tasks of Koba ran."
  def checks(config) do
    for %{state: "open", kind: "check", repository: "" <> repository} = finding <- Findings.all(),
        entry = Config.find(config, repository) do
      log = Findings.with_log(finding).log_end
      title = "The check #{finding.name} fails in Koba"

      %{
        repository: entry["repository"],
        project: finding.project,
        source: "check",
        title: title,
        text: Enum.join(Enum.reject([title, signature(log)], &is_nil/1), "\n"),
        place: "mise run #{finding.name}",
        version: nil,
        url: nil,
        count: finding.count,
        first_at: finding.first_at,
        last_at: finding.last_at,
        fingerprint:
          Event.fingerprint(entry["repository"], signature(log) || "check #{finding.name}"),
        detail: %{log: log, path: Koba.Tasks.path(finding.task, finding.run)}
      }
    end
  end

  @doc "The open tickets that nobody looked at. Only the tickets of an account that is input count."
  def issues(config, repositories) do
    now = DateTime.utc_now(:second)

    for ticket <- Board.report(repositories).tickets,
        untouched?(ticket),
        input?(config, ticket) do
      title = "The new issue #{ticket.number} has no triage: #{ticket.title}"

      %{
        repository: ticket.repository,
        source: "issue",
        title: String.slice(title, 0, 200),
        text: ticket.title,
        place: nil,
        version: nil,
        url: ticket.url,
        count: 1,
        first_at: ticket.updated_at || now,
        last_at: ticket.updated_at || now,
        fingerprint: Event.fingerprint(ticket.repository, ticket.title),
        detail: %{issue: to_string(ticket.number)}
      }
    end
  end

  defp untouched?(ticket) do
    ticket.assignees == [] and ticket.assigned in [nil, false] and ticket.priority in [nil, 0, ""] and
      ticket.board_status in [nil, ""]
  end

  # Without a list in `koba.json`, the repository has no rule about accounts.
  defp input?(config, ticket) do
    case Trusted.list(config, ticket.repository) do
      nil -> true
      list -> Trusted.trusted?(list, ticket.author, kind(ticket.author_kind))
    end
  end

  defp kind(kind) when kind in [:user, :app, :member], do: kind
  defp kind(kind) when kind in ~w(user app member), do: String.to_existing_atom(kind)
  defp kind(_kind), do: :unknown

  @failure ~r/(\*\* \(|\berror\b[:\[ ]|\bfailed\b|\bfailure\b|\bnot ok\b|\bpanic\b|\bexception\b|\bfatal\b)/i

  @doc "The first line of a log that says what failed, or nil. Two sources with the same line are one event."
  def signature(nil), do: nil

  def signature(log) do
    log
    |> String.split("\n", trim: true)
    # The time that GitHub puts before each line.
    |> Enum.map(&String.replace(&1, ~r/\A\d{4}-\d\d-\d\dT[\d:.]+Z\s*/, ""))
    |> Enum.find(&(&1 =~ @failure and String.length(String.trim(&1)) > 12))
    |> case do
      nil -> nil
      line -> line |> String.trim() |> String.slice(0, 300)
    end
  end

  defp time("" <> text) do
    case DateTime.from_iso8601(text) do
      {:ok, time, _} -> DateTime.truncate(time, :second)
      _ -> DateTime.utc_now(:second)
    end
  end

  defp time(_), do: DateTime.utc_now(:second)
end
