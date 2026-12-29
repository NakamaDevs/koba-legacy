defmodule Koba.Api.Pages.Jobs do
  @moduledoc "Tasks, their runs, their logs, and their errors for `Koba.Api.Pages`."

  alias Koba.Api.Size
  alias Koba.{Repo, Tasks, Workspace}
  alias Koba.Tasks.{Checks, Findings, Item, Lanes, Run, Span, Trace, Watch}

  # A longer line of a log is more than one item.
  @line 1_000

  def tasks(_fields) do
    {reads, reviews} = Enum.split_with(Tasks.overview(), &Tasks.read?(&1.task))
    alerts = Watch.open_alerts()

    summary =
      Map.merge(processor(), %{
        warnings: length(alerts),
        config_error: Workspace.config_error(),
        server: Koba.ServerMode.on?()
      })

    {:ok, summary,
     [
       {"warnings", Size.part(alerts, &alert/1)},
       {"queue", Size.part(Tasks.queue(), &job/1)},
       {"lanes", Size.part(lanes())},
       {"reviews", Size.part(reviews, &row/1)},
       {"reads", Size.part(reads, &row/1)}
     ]}
  end

  def task(%{"id" => id} = fields) do
    with %{} = task <- Tasks.find(id),
         {last, count} = Tasks.history(id, Tasks.charted()),
         {:ok, run} <- run(id, fields["run"], last) do
      {:ok, about(task, run, last), parts(task, run, count, fields)}
    else
      _ -> {:error, :not_found}
    end
  end

  defp run(_id, nil, []), do: {:ok, nil}
  defp run(id, nil, [last | _]), do: {:ok, Tasks.get_run(id, last.id)}

  defp run(id, number, _last),
    do: if(run = Tasks.get_run(id, number), do: {:ok, run}, else: :error)

  defp about(task, run, last) do
    paused? = Tasks.paused?(task["id"])
    durations = Tasks.durations(last)

    %{
      id: task["id"],
      name: task["name"],
      about: Tasks.about(task),
      schedule: Tasks.schedule_text(task),
      paused: paused?,
      next: Tasks.next(task, List.first(last), paused?),
      run: run && short(run),
      steps: Enum.map(Tasks.progress(task, run), &step/1),
      numbers: run && Tasks.numbers(run, Trace.tree(run.id)),
      longest_seconds: if(durations.bars != [], do: durations.longest),
      usual_seconds: durations.usual,
      server: Koba.ServerMode.on?()
    }
  end

  defp parts(task, run, count, fields) do
    id = task["id"]

    [
      {"pieces", Size.part(pieces(run, fields), &piece/1)},
      {"projects", Size.part(if(run, do: run.items, else: []), &project_row(&1, run))},
      {"checks", Size.part(Tasks.check_metrics(id), &metric/1)},
      {"runs",
       %{
         total: count,
         read: fn from, most ->
           id |> Tasks.history(from + most) |> elem(0) |> Enum.drop(from) |> Enum.map(&short/1)
         end
       }},
      {"warnings", Size.part(Enum.filter(Watch.open_alerts(), &(&1.task_id == id)), &alert/1)},
      {"queue", Size.part(Enum.filter(Tasks.queue(), &(&1.task["id"] == id)), &job/1)},
      {"lanes", Size.part(lanes())},
      {"code", Size.part(Tasks.steps(task), &code(&1, task))}
    ]
  end

  defp pieces(nil, _fields), do: []

  defp pieces(run, fields) do
    for {_depth, span} = row <- Trace.tree(run.id),
        fields["state"] in [nil, span.state],
        same?(fields["repository"], Trace.repository(span)),
        fields["check"] in [nil, span.name],
        do: row
  end

  # Names of repositories compare without case, as on GitHub.
  defp same?(nil, _repository), do: true
  defp same?(_name, nil), do: false
  defp same?(name, repository), do: String.downcase(name) == String.downcase(repository)

  def log(%{"item" => id}) do
    with %Span{} = span <- Repo.get(Span, id), %Run{} = run <- Repo.get(Run, span.run_id) do
      lines = lines(span.log)
      summary = {0, span} |> piece() |> Map.merge(%{task: run.task_id, run: run.id})
      {:ok, summary, [{"lines", Map.put(Size.part(lines), :tail, true)}]}
    else
      nil -> {:error, :not_found}
    end
  end

  def project(%{"item" => id}) do
    with %Item{} = item <- Repo.get(Item, id), %Run{} = run <- Repo.get(Run, item.run_id) do
      summary = item |> project_row(run) |> Map.merge(%{task: run.task_id, run: run.id})

      {:ok, summary,
       [
         {"report", Size.part(lines(item.report))},
         {"preview", Size.part(lines(item.steps["publish"]["preview"]))},
         {"checks", Size.part(Tasks.item_checks(item), &check(&1, run))},
         {"errors",
          Size.part(
            Tasks.item_errors(item),
            &%{repository: &1["repository"], error: Checks.clean(&1["error"])}
          )}
       ]}
    else
      nil -> {:error, :not_found}
    end
  end

  def errors(fields) do
    found =
      for finding <- Findings.all(),
          same?(fields["repository"], finding.repository),
          fields["check"] in [nil, finding.name],
          do: finding

    state = fields["state"] || "open"
    shown = Enum.filter(found, &(state in ["all", &1.state]))
    open = Enum.count(found, &(&1.state == "open"))
    runs = if fields["repository"] || fields["check"], do: [], else: Findings.runs()

    {:ok, %{state: state, open: open, closed: length(found) - open, runs: length(runs)},
     [{"findings", Size.part(shown, &Findings.with_log/1)}, {"runs", Size.part(runs)}]}
  end

  defp row(%{task: task, run: run} = row) do
    %{
      id: task["id"],
      name: task["name"],
      about: Tasks.about(task),
      schedule: Tasks.schedule_text(task),
      paused: row.paused?,
      next: row.next,
      run: run && Map.put(short(run), :now_at, Tasks.now_at(row))
    }
  end

  defp short(run) do
    run
    |> Map.take([:id, :state, :trigger, :started_at, :finished_at, :error])
    |> Map.put(:seconds, run.finished_at && DateTime.diff(run.finished_at, run.started_at))
  end

  defp step(step),
    do: Map.take(step, [:key, :name, :state, :text, :total, :finished, :by_hand])

  defp piece({depth, span}) do
    span
    |> Map.take([:id, :parent_id, :kind, :name, :state, :started_at, :attributes])
    |> Map.merge(%{
      depth: depth,
      repository: Trace.repository(span),
      seconds: Float.round(Trace.seconds(span), 1)
    })
  end

  defp project_row(item, run) do
    checks = Tasks.item_checks(item)

    steps =
      for key <- ~w(checks report publish), into: %{} do
        step = item.steps[key] || %{}

        {key,
         %{
           state: Tasks.item_state(item, key, run),
           text: step["text"],
           by_hand: step["by_hand"]
         }}
      end

    %{
      id: item.id,
      name: item.name,
      url: item.url,
      steps: steps,
      has_report: item.report != nil,
      checks: length(checks),
      failed_checks: Enum.count(checks, &(&1["state"] == "failed")),
      errors: length(Tasks.item_errors(item))
    }
  end

  defp check(check, run) do
    %{
      name: check["name"],
      repository: check["repository"],
      state: Tasks.check_state(check, run),
      seconds: check["seconds"],
      code: check["code"] && Checks.clean(check["code"]),
      output: check["output"] && Checks.clean(check["output"])
    }
  end

  defp metric(check) do
    %{
      check: check.subject,
      state: check.state,
      last_seconds: check.last,
      usual_seconds: check.usual,
      count: check.count,
      failed: check.failed
    }
  end

  defp code({key, name}, task) do
    code = Tasks.code(task, key)
    %{step: name, source: Tasks.source(key), code: code && Checks.clean(code)}
  end

  defp alert(alert),
    do: Map.take(alert, [:id, :task_id, :run_id, :kind, :subject, :text, :created_at])

  defp job(job), do: %{task: job.task["id"], name: job.task["name"], about: job.about}

  defp lanes, do: if(status = Lanes.status(), do: status.lanes, else: [])

  defp processor do
    status = Lanes.status()
    %{processor_percent: status && status.processor, processor_limit: status && status.limit}
  end

  # The redaction needs the whole text, because a key can be at the end of a line.
  defp lines(nil), do: []
  defp lines(""), do: []

  defp lines(text) do
    text
    |> Checks.clean()
    |> Koba.Api.Answer.clean()
    |> String.split("\n")
    |> Enum.flat_map(&pieces_of/1)
  end

  defp pieces_of(line) when byte_size(line) <= @line, do: [line]

  defp pieces_of(line) do
    {first, rest} = String.split_at(line, @line)
    if rest == "", do: [first], else: [first | pieces_of(rest)]
  end
end
