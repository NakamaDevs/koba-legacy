defmodule Koba.Tasks do
  @moduledoc """
  The tasks that Koba does at fixed times, and their runs. See `docs/specs/k12-tasks.md`.

  A review comes from `tasks` in `koba.json`. A read is one of Koba's own regular reads. A board task keeps the
  board of one repository current, see `docs/specs/k44-keep-the-board-current.md`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Config, Repo, ServerMode, Upkeep, Workspace}
  alias Koba.Tasks.{Checks, Item, Publisher, Run, Schedule, Server, Setting, Span, Trace, Writer}

  @topic "tasks"

  # One interval for all the reads, so that they do not load the computer or GitHub.
  @read_minutes 30

  @reads [
    %{
      "id" => "read-tickets",
      "name" => "Read the tickets",
      "about" => "Reads the open tickets of GitHub and Linear.",
      "minutes" => @read_minutes,
      "steps" => [
        {"tickets", "Read each repository"},
        {"unplaced", "Read the tickets with no repository"}
      ],
      "process" => Koba.Observer.Poller
    },
    %{
      "id" => "read-pulls",
      "name" => "Read the pull requests",
      "about" => "Reads the open pull requests, and the merged ones that are new.",
      "minutes" => @read_minutes,
      "steps" => [{"pulls", "Read each repository"}],
      "process" => Koba.Pulls.Poller
    },
    %{
      "id" => "read-workspace",
      "name" => "Read the workspace",
      "about" => "Reads koba.json, the counts of GitHub, and the clones on this computer.",
      "minutes" => @read_minutes,
      "steps" => [{"file", "Read koba.json"}, {"repositories", "Read GitHub and the clones"}],
      "process" => Koba.Workspace.Poller
    },
    %{
      "id" => "read-leftovers",
      "name" => "Read the leftovers",
      "about" => "Finds what closed tickets left on this computer. It removes nothing.",
      "minutes" => @read_minutes,
      "steps" => [{"leftovers", "Read the closed tickets and the disk"}],
      "process" => Koba.Cleanup.Poller
    },
    %{
      "id" => "read-tasks",
      "name" => "Read the repository tasks",
      "about" => "Reads the mise tasks of each clone, with their code. It runs none of them.",
      "minutes" => @read_minutes,
      "steps" => [{"tasks", "Read the default branch of each clone"}],
      "process" => Koba.Tasks.CatalogPoller
    },
    %{
      "id" => "read-sessions",
      "name" => "Read the agent sessions",
      "about" =>
        "Reads the Entire checkpoints of each clone, without the network. It changes nothing there.",
      "minutes" => @read_minutes,
      "steps" => [
        {"checkpoints", "Read the new checkpoints"},
        {"titles", "Read the titles of the changed sessions"}
      ],
      "process" => Koba.Sessions.Poller
    }
  ]

  @review_steps [
    {"projects", "Find the active projects"},
    {"checks", "Run the checks"},
    {"report", "Write the report"},
    {"publish", "Publish to Discord"}
  ]

  @board_steps [
    {"read", "Read the board"},
    {"preview", "Make the preview"},
    {"run", "Change GitHub"}
  ]

  def step_name("dry-run"), do: "Dry run of the publication"
  def step_name("run"), do: "Change GitHub"
  def step_name("back"), do: "Take back"

  def step_name(key) do
    case List.keyfind(@review_steps, key, 0) do
      {_, name} -> name
      nil -> key
    end
  end

  @doc "The name of a step of a task."
  def step_name_of(task_id, key) do
    case find(task_id) do
      nil -> step_name(key)
      task -> task |> steps() |> List.keyfind(key, 0, {key, step_name(key)}) |> elem(1)
    end
  end

  def queue, do: Server.queue()
  def remove(number), do: Server.remove(number)

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)

  # Each of these modules gives its tasks with `tasks/0`, and does a run with `run/2`. A task of them has the
  # module in "program", its steps in "steps", and its text in "about". See `Koba.Tasks.Program`.
  @programs [Koba.Tasks.Owner, Koba.RunsReview, Koba.Triage, Koba.Dependabot]

  @doc "The reviews of `tasks` in `koba.json`. An entry with a kind is a task of a program."
  def reviews, do: Enum.reject(Workspace.config()["tasks"], & &1["kind"])

  @doc "The tasks that are not a review, a board, or a read. A server has none."
  def programs do
    if ServerMode.on?() do
      []
    else
      for module <- @programs,
          Code.ensure_loaded?(module),
          task <- module.tasks(),
          do: Map.put(task, "program", module)
    end
  end

  @doc "The task for the board of each repository that has `board` in `koba.json`. A server has none."
  def boards do
    if ServerMode.on?() do
      []
    else
      for {repository, board} <- Config.boards(Workspace.config()) do
        %{
          "id" => "board:" <> repository,
          "name" => "Board of #{repository}",
          "about" =>
            "Compares the board with its rules. It changes GitHub only after you accept.",
          "repository" => repository,
          "schedule" => board["schedule"],
          "model" => board["model"],
          "steps" => @board_steps
        }
      end
    end
  end

  # A server has no clones and no reviews. See `docs/specs/k36-sign-in-to-the-server.md`.
  @workspace "Reads koba.json, and the counts of GitHub."

  def all do
    if ServerMode.on?() do
      for %{"id" => id} = read <- @reads, id in ~w(read-tickets read-pulls read-workspace) do
        if id == "read-workspace",
          do: %{read | "about" => @workspace, "steps" => server_steps()},
          else: read
      end
    else
      reviews() ++ boards() ++ programs() ++ @reads
    end
  end

  defp server_steps, do: [{"file", "Read koba.json"}, {"repositories", "Read GitHub"}]

  def find(id), do: Enum.find(all(), &(&1["id"] == id))

  def read?(task), do: is_map_key(task, "process")
  def board?(task), do: String.starts_with?(task["id"], "board:")
  def program?(task), do: is_map_key(task, "program")
  def review?(task), do: not (read?(task) or board?(task) or program?(task))
  def steps(task), do: task["steps"] || @review_steps

  @doc "The address of a task, with one of its runs. The task of a board has its own page."
  def path(task_id, run_id \\ nil) do
    case {Upkeep.repository(task_id), run_id} do
      {nil, nil} -> "/tasks/#{task_id}"
      {nil, run_id} -> "/tasks/#{task_id}?run=#{run_id}"
      {repository, _} -> "/boards/#{repository}"
    end
  end

  def about(%{"about" => about}), do: about

  def about(task) do
    projects =
      if task["projects"] == "open",
        do: "each project that is not finished",
        else: "each active project"

    checks =
      case task["checks"] do
        [] -> "It runs no checks."
        ["checks"] -> "It runs the checks that each repository defines."
        names -> "It runs #{Enum.join(names, ", ")} where a repository has it."
      end

    "Reviews #{projects} in Linear. #{checks} #{task["model"]} writes the report."
  end

  @doc "The code of a step of Koba, as text, or nil when a step has no code yet."
  def code(task, key) do
    case {read?(task) or program?(task), key} do
      {true, _} ->
        program_code(task, key)

      {_, "projects"} ->
        Koba.Linear.Client.review_queries()

      {_, "checks"} ->
        Checks.code()

      {_, "report"} ->
        Writer.code(task["model"], task["prompt"])

      {_, "publish"} ->
        "POST /v1/messages of Oshaberi, after you confirm:\n\n" <>
          Publisher.text("<task>", "<project>", "<report>")
    end
  end

  defp program_code(%{"program" => module} = task, key) do
    if function_exported?(module, :code, 2), do: module.code(task, key)
  end

  defp program_code(_task, _key), do: nil

  @sources %{
    "tickets" => "observer/poller.ex",
    "unplaced" => "unplaced.ex",
    "pulls" => "pulls.ex",
    "file" => "config.ex",
    "repositories" => "workspace.ex",
    "leftovers" => "cleanup.ex",
    "tasks" => "tasks/catalog.ex",
    "checkpoints" => "sessions.ex",
    "titles" => "sessions.ex",
    "projects" => "tasks/review.ex",
    "checks" => "tasks/checks.ex",
    "report" => "tasks/writer.ex",
    "publish" => "tasks/publisher.ex"
  }

  @doc "The file of Koba that does the step."
  def source(key), do: "lib/koba/" <> Map.get(@sources, key, "tasks.ex")

  @doc "The file of the step of a task. A program names its own file."
  def source(%{"source" => source}, _key), do: source
  def source(_task, key), do: source(key)

  @doc "The time between two regular reads, in milliseconds."
  def read_interval, do: :timer.minutes(@read_minutes)

  # The page can change the minutes of a program.
  def schedule_text(%{"minutes" => _, "program" => _} = task),
    do: "Every #{minutes(task)} minutes"

  def schedule_text(%{"minutes" => minutes}), do: "Every #{minutes} minutes"
  def schedule_text(%{"schedule" => nil}), do: "Only by hand"
  def schedule_text(task), do: Schedule.text(task["schedule"])

  @doc "The minutes between two runs of a task that has no time of the day. The page Settings can change them."
  def minutes(task), do: option(task["id"], "minutes", task["minutes"])

  @doc "A setting of a task that the page keeps, or the default."
  def option(task_id, key, default \\ nil) do
    case Repo.get(Setting, task_id) do
      %{options: %{^key => value}} -> value
      _ -> default
    end
  end

  def put_option(task_id, key, value) do
    setting =
      Repo.get(Setting, task_id) || %Setting{task_id: task_id, since: DateTime.utc_now(:second)}

    setting
    |> Ecto.Changeset.change(options: Map.put(setting.options || %{}, key, value))
    |> Repo.insert_or_update!()

    broadcast(task_id)
    :ok
  end

  @doc "If a task with minutes must run now: it has no run, or its last run ended long enough ago."
  def interval_due?(task, now) do
    id = task["id"]
    last = Repo.one(from r in Run, where: r.task_id == ^id, order_by: [desc: r.id], limit: 1)

    cond do
      last == nil -> true
      last.finished_at == nil -> false
      DateTime.diff(now, last.finished_at, :second) >= minutes(task) * 60 -> true
      true -> early?(task, now, last.finished_at)
    end
  end

  # A program can ask for a run before its time, with a check that uses no model. It gets the end of its last
  # run, so that one cause starts only one run.
  defp early?(%{"program" => module}, now, last_end),
    do: function_exported?(module, :early?, 2) and module.early?(now, last_end)

  defp early?(_task, _now, _last_end), do: false

  @doc "The next time in UTC, or nil."
  def next(task, last_run, paused?, now \\ DateTime.utc_now(:second))
  def next(_task, _last_run, true, _now), do: nil
  def next(%{"minutes" => _}, nil, _paused, _now), do: nil
  def next(%{"schedule" => nil}, _last_run, _paused, _now), do: nil

  def next(%{"minutes" => _, "program" => _} = task, last_run, _paused, _now),
    do: DateTime.add(last_run.finished_at || last_run.started_at, minutes(task), :minute)

  def next(%{"minutes" => minutes}, last_run, _paused, _now),
    do: DateTime.add(last_run.finished_at || last_run.started_at, minutes, :minute)

  def next(task, _last_run, _paused, now),
    do: task["schedule"] |> Schedule.next(Schedule.to_local(now)) |> Schedule.to_utc()

  @doc "Each task with its last run and its next time. A board that works on an earlier run gives this one."
  def overview do
    paused = Repo.all(from s in Setting, where: s.paused, select: s.task_id)

    runs =
      Repo.all(
        from r in Run,
          distinct: r.task_id,
          order_by: [
            asc: r.task_id,
            desc: like(r.task_id, "board:%") and r.state == "running",
            desc: r.id
          ],
          preload: :items
      )
      |> Map.new(&{&1.task_id, &1})

    for task <- all() do
      run = runs[task["id"]]
      paused? = task["id"] in paused
      %{task: task, run: run, paused?: paused?, next: next(task, run, paused?), waits: hold(task)}
    end
  end

  @doc "The last runs without their projects, and the count of all runs."
  def history(task_id, limit) do
    query = from r in Run, where: r.task_id == ^task_id
    runs = Repo.all(from r in query, order_by: [desc: r.id], limit: ^limit)
    {runs, Repo.aggregate(query, :count)}
  end

  def get_run(task_id, id),
    do: Repo.one(from r in Run, where: r.id == ^id and r.task_id == ^task_id, preload: :items)

  @doc """
  The checks of a task over its last 20 runs: the last result, the usual time, and the
  failures. The slowest one is first.
  """
  def check_metrics(task_id) do
    last =
      from r in Run, where: r.task_id == ^task_id, order_by: [desc: r.id], limit: 20, select: r.id

    Repo.all(
      from s in Span,
        where: s.kind == "check" and s.run_id in subquery(last) and s.state in ["done", "failed"],
        order_by: s.id,
        select: struct(s, [:subject, :state, :started_at, :finished_at])
    )
    |> Enum.group_by(& &1.subject)
    |> Enum.map(fn {subject, spans} ->
      %{
        subject: subject,
        state: List.last(spans).state,
        last: Trace.seconds(List.last(spans)),
        usual: spans |> Enum.map(&Trace.seconds/1) |> Koba.Tasks.Watch.median(),
        count: length(spans),
        failed: Enum.count(spans, &(&1.state == "failed"))
      }
    end)
    |> Enum.sort_by(&(-&1.last))
  end

  # The runs of the chart of a task.
  @charted 30

  def charted, do: @charted

  @doc "The times of the last runs, the oldest first, with the longest and the usual one."
  def durations(runs) do
    bars =
      for run <- runs |> Enum.take(@charted) |> Enum.reverse(),
          run.finished_at,
          do: {run, DateTime.diff(run.finished_at, run.started_at)}

    longest = bars |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end) |> max(1)
    usual = Koba.Tasks.Watch.median(for {%{state: "done"}, seconds} <- bars, do: seconds)
    %{bars: bars, longest: longest, usual: usual}
  end

  @doc "The numbers of a run, with `trace` from `Koba.Tasks.Trace.tree/1`."
  def numbers(run, trace, now \\ DateTime.utc_now()) do
    sum = fn key -> trace |> Enum.map(fn {_, s} -> s.attributes[key] || 0 end) |> Enum.sum() end

    %{
      seconds: DateTime.diff(run.finished_at || now, run.started_at),
      pieces: length(trace),
      errors: Enum.count(trace, fn {_, span} -> span.state == "failed" end),
      input_tokens: sum.("input tokens"),
      output_tokens: sum.("output tokens"),
      cost: sum.("cost in USD")
    }
  end

  @doc "The step that is open now, with its place, for a row of `overview/0`."
  def now_at(row) do
    steps = if row.run.state == "running", do: progress(row.task, row.run), else: []

    case Enum.find_index(steps, &(&1.state in ["running", "waiting"])) do
      nil -> nil
      index -> "Step #{index + 1} of #{length(steps)}: #{Enum.at(steps, index).name}"
    end
  end

  @doc "The checks of a project. Runs of an older Koba have no code."
  def item_checks(item) do
    for repository <- item.checks,
        result <- repository["results"] || [],
        do: Map.put(result, "repository", repository["repository"])
  end

  @doc "The repositories of a project that Koba could not check."
  def item_errors(item), do: Enum.filter(item.checks, & &1["error"])

  @doc "The state of a check. One that was open when its run ended has the state of the run."
  def check_state(%{"state" => "passed"}, _run), do: "done"

  def check_state(%{"state" => state}, _run) when state not in ["running", "waiting"], do: state
  def check_state(%{"state" => state}, %{state: "running"}), do: state
  def check_state(%{"state" => "running"}, run), do: run.state
  def check_state(_check, _run), do: "skipped"

  def time_text(seconds) when seconds < 10, do: "#{Float.round(seconds / 1, 1)} s"
  def time_text(seconds) when seconds < 60, do: "#{round(seconds)} s"

  def time_text(seconds) do
    seconds = round(seconds)

    if seconds < 3600,
      do: "#{div(seconds, 60)} min #{rem(seconds, 60)} s",
      else: "#{div(seconds, 3600)} h #{div(rem(seconds, 3600), 60)} min"
  end

  @doc "A time on the clock of this computer."
  def clock(time), do: time |> Schedule.to_local() |> Calendar.strftime("%a %Y-%m-%d %H:%M")

  # A person cannot start the read of the tickets again in this time, in seconds.
  @rest 60

  @doc """
  Why a person cannot start this task now, or nil: a text, and the time of the next start. During a read,
  this time is not known. Only the read of the tickets has this limit, and its regular reads do not.
  """
  def rest(%{"id" => "read-tickets" = id}) do
    now = DateTime.utc_now(:second)
    last = Repo.one(from r in Run, where: r.task_id == ^id, order_by: [desc: r.id], limit: 1)
    until = last && last.finished_at && DateTime.add(last.finished_at, @rest)

    cond do
      last == nil ->
        nil

      until == nil ->
        %{until: nil, text: "Koba reads the tickets now."}

      DateTime.diff(until, now) in 1..@rest ->
        time = Calendar.strftime(until, "%H:%M:%S UTC")

        %{
          until: until,
          text: "Koba read the tickets a moment ago. The next read can start at #{time}."
        }

      true ->
        nil
    end
  end

  def rest(_task), do: nil

  @doc "Starts a task by hand."
  def start(task, choice \\ nil) do
    cond do
      not read?(task) -> Server.start(task, choice)
      Process.whereis(task["process"]) == nil -> {:error, "The reads of Koba are not on"}
      rest = rest(task) -> {:error, rest.text}
      true -> send(task["process"], :run_now) && {:ok, :started}
    end
  end

  def stop(run_id), do: Server.stop(run_id)

  @doc "Runs one step by hand, for some projects of a run that ended. `Koba.Upkeep` starts the steps of a board."
  def start_step(task, run, key, items) when key in ["checks", "report", "publish", "dry-run"],
    do: Server.start_step(task, run, key, Enum.map(items, & &1.id))

  @doc "Opens a run that ended. Its first end stays, so that the metrics stay."
  def reopen(task_id, run_id) do
    case get_run(task_id, run_id) do
      %{state: state} = run when state != "running" ->
        run = run |> Ecto.Changeset.change(state: "running", error: nil) |> Repo.update!()
        broadcast(task_id)
        run

      _ ->
        nil
    end
  end

  @doc "Marks a step that a person started, with the state that it had."
  def by_hand(item, key) do
    old = item.steps[key] || %{}
    # The error or the text of before does not belong to the new try.
    now = DateTime.to_iso8601(DateTime.utc_now(:second))
    before = old["state"] || "skipped"

    step =
      Map.merge(old, %{"state" => "waiting", "text" => nil, "by_hand" => now, "before" => before})

    item |> Ecto.Changeset.change(steps: Map.put(item.steps, key, step)) |> Repo.update!()
  end

  @doc "The projects that the button of a step runs: those that did not do it, or else all."
  def left(run, key) do
    items = Enum.filter(run.items, &can_run?(&1, key))
    left = Enum.reject(items, &(item_state(&1, key, run) in ["done", "problem"]))
    if left == [] and key != "publish", do: items, else: left
  end

  @doc "A project can publish a report one time."
  def can_run?(item, "publish"),
    do:
      item.report != nil and
        get_in(item.steps, ["publish", "state"]) not in ~w(done waiting running)

  def can_run?(item, key),
    do:
      key in ["checks", "report"] and
        get_in(item.steps, [key, "state"]) not in ~w(waiting running)

  def paused?(task_id),
    do: Repo.exists?(from s in Setting, where: s.task_id == ^task_id and s.paused)

  @doc "A time that passes during the pause does not run later."
  def pause(task, paused?) do
    now = DateTime.utc_now(:second)
    setting(task, now)

    Repo.update_all(from(s in Setting, where: s.task_id == ^task["id"]),
      set: [paused: paused?, since: now]
    )

    broadcast(task["id"])
  end

  @doc "The setting of a review. A new or changed schedule applies from now."
  def setting(task, now) do
    schedule = task["schedule"]

    workspace = workspace_id(task)

    case Repo.get(Setting, task["id"]) do
      %{schedule: ^schedule, workspace_id: ^workspace} = setting ->
        setting

      # An older row gets the ID of its workspace, and its schedule applies from the same time as before.
      %{schedule: ^schedule} = setting ->
        setting |> Ecto.Changeset.change(workspace_id: workspace) |> Repo.update!()

      old ->
        (old || %Setting{task_id: task["id"]})
        |> Ecto.Changeset.change(schedule: schedule, since: now, workspace_id: workspace)
        |> Repo.insert_or_update!()
    end
  end

  @doc """
  The ID of the workspace of a task or of its ID, for its schedule and for each run. A task of one repository,
  such as a board, has the workspace of that repository. Each other task has the workspace of the root. The answer is
  nil when Koba cannot tell which workspace it is (#122).
  """
  def workspace_id(%{"repository" => "" <> repository}), do: identity(repository)
  def workspace_id("board:" <> repository), do: identity(repository)
  def workspace_id(_task), do: identity(nil)

  defp identity(repository),
    do: Koba.Workspaces.Identity.id(Application.fetch_env!(:koba, :workspace), repository)

  def slot_done?(task_id, slot),
    do: Repo.exists?(from r in Run, where: r.task_id == ^task_id and r.slot >= ^slot)

  @doc "Closes the open runs of a read. It has one process, so an open run is one that broke."
  def close_broken(task_id) do
    for id <-
          Repo.all(
            from r in Run, where: r.task_id == ^task_id and r.state == "running", select: r.id
          ),
        do: close(id, "interrupted")
  end

  @doc "Opens a run."
  def open(task_id, trigger, slot \\ nil, choice \\ nil) do
    run =
      Repo.insert!(%Run{
        task_id: task_id,
        trigger: trigger,
        slot: slot,
        choice: choice,
        state: "running",
        workspace_id: workspace_id(task_id),
        started_at: DateTime.utc_now(:second)
      })

    broadcast(task_id)
    run
  end

  @doc "Closes a run that is open. A step that is open gets the same state."
  def close(run_id, state, error \\ nil) do
    now = DateTime.utc_now(:second)
    run = Run |> Repo.get!(run_id) |> Repo.preload(:items)

    if run.state == "running" do
      for item <- run.items,
          do:
            item |> Ecto.Changeset.change(steps: close_steps(item.steps, state)) |> Repo.update!()

      Trace.close(run_id, state)
      Upkeep.close_run(run_id, state)

      run
      |> Ecto.Changeset.change(
        state: state,
        error: error,
        steps: close_steps(run.steps, state),
        finished_at: run.finished_at || now,
        judged: false
      )
      |> Repo.update!()

      broadcast(run.task_id)

      # A bad end gives a warning, and `Koba.Tasks.Watcher` keeps it. A board also says only by a warning that it waits.
      task = find(run.task_id) || %{"name" => run.task_id}

      # A task that runs many times each day would fill the list.
      if state == "done" and not String.starts_with?(run.task_id, "read-") and
           Upkeep.repository(run.task_id) == nil and task["minutes"] == nil,
         do: Koba.Notices.review(run, task["name"])
    end

    :ok
  end

  defp close_steps(steps, state) do
    Map.new(steps, fn
      {key, %{"state" => open} = step} when open in ["running", "waiting"] ->
        {key, mark(step, state)}

      other ->
        other
    end)
  end

  def interrupt_open_runs do
    for id <- Repo.all(from r in Run, where: r.state == "running", select: r.id),
        do: close(id, "interrupted")

    Upkeep.interrupt()
  end

  @doc "Saves the state of one step of a run or of an item, and more changes."
  def step(record, key, state, text \\ nil, changes \\ []),
    do: step(record, key, state, text, %{}, changes)

  def step(record, key, state, text, more, changes) do
    step =
      record.steps[key]
      |> Kernel.||(%{})
      |> Map.delete("preview")
      |> mark(state)
      |> Map.put("text", text)
      |> Map.merge(more)

    record =
      record
      |> Ecto.Changeset.change([{:steps, Map.put(record.steps, key, step)} | changes])
      |> Repo.update!()

    broadcast(:step)
    record
  end

  defp mark(step, state) do
    now = DateTime.to_iso8601(DateTime.utc_now(:second))

    if state == "running",
      do: Map.merge(step, %{"state" => state, "started_at" => now}),
      else: Map.merge(step, %{"state" => state, "finished_at" => now})
  end

  def add_items(run, projects) do
    for project <- projects,
        do: Repo.insert!(%Item{run_id: run.id, name: project["name"], url: project["url"]})
  end

  # A regular read that waits reads again after this time at the latest, in seconds. Without it, Koba
  # does not see a ticket that somebody made in the tracker while nothing was open.
  @longest_wait 6 * 60 * 60

  @doc """
  The one place that starts a regular read at its time. The read does not start while its schedule is
  paused, and it waits while nothing is open: no run of a ticket, no line in the queue, and no change since
  its last read. A start by hand does not come here, so it always reads. Gives the result of `record/3`, or
  `{:waits, text}`.
  """
  def read(task_id, steps, now \\ DateTime.utc_now(:second)) do
    case hold(find(task_id), now) do
      nil -> record(task_id, "schedule", steps)
      text -> {:waits, text}
    end
  end

  @doc """
  Why a regular read does not start now, or nil. The first read after the start of Koba always runs, because
  the pages need it.
  """
  def hold(task, now \\ DateTime.utc_now(:second))

  def hold(%{"process" => _} = task, now) do
    id = task["id"]
    last = Repo.one(from r in Run, where: r.task_id == ^id, order_by: [desc: r.id], limit: 1)
    at = last && last.finished_at

    cond do
      paused?(id) ->
        "The schedule is paused. This read starts only by hand."

      at == nil or DateTime.compare(last.started_at, started_at()) == :lt ->
        nil

      DateTime.diff(now, at) >= @longest_wait or movement?(at) ->
        nil

      true ->
        "Waits: no run is open, the queue is empty, and nothing changed since the last read. It reads " <>
          "again when there is work, and at the latest at #{clock(DateTime.add(at, @longest_wait))}."
    end
  end

  def hold(_task, _now), do: nil

  # The time at which this Koba started.
  defp started_at do
    {milliseconds, _} = :erlang.statistics(:wall_clock)
    DateTime.add(DateTime.utc_now(), -milliseconds, :millisecond)
  end

  # If a run of a ticket is open, the queue has a line, or something changed after `at`: a run, the queue, or
  # a task that a person started.
  defp movement?(at) do
    alias Koba.Work.QueueLine

    Repo.exists?(
      from r in Koba.Work.Run,
        where: (is_nil(r.finished_at) and is_nil(r.pause)) or r.changed_at > ^at
    ) or
      Repo.exists?(
        from l in QueueLine,
          where:
            (is_nil(l.ended_at) and is_nil(l.aside_at)) or l.added_at > ^at or l.ended_at > ^at
      ) or
      Repo.exists?(from r in Run, where: r.trigger == "manual" and r.started_at > ^at)
  end

  @doc """
  Does the steps of a read and saves them as a run. Each step gives `:ok`, a text, or an
  error, and an error does not stop the next step.
  """
  def record(task_id, trigger, steps) do
    close_broken(task_id)
    run = open(task_id, trigger)
    names = Map.new(steps(find(task_id)))
    Trace.attach(run)

    try do
      run =
        Enum.reduce(steps, run, fn {key, work}, run ->
          run = step(run, key, "running")

          case Trace.span("step", names[key], fn _ -> outcome(work.()) end) do
            {:ok, text} -> step(run, key, "done", text)
            {:error, reason} -> step(run, key, "failed", message(reason))
            _ -> step(run, key, "done")
          end
        end)

      failed? = Enum.any?(run.steps, fn {_, step} -> step["state"] == "failed" end)
      close(run.id, if(failed?, do: "failed", else: "done"))
    rescue
      error ->
        close(run.id, "failed", "Koba had an error in this run")
        reraise error, __STACKTRACE__
    after
      Trace.attach(nil)
    end
  end

  defp outcome({:ok, text} = value), do: {value, log: text}
  defp outcome({:error, reason} = value), do: {value, state: "failed", log: message(reason)}
  defp outcome(value), do: {value, []}

  def message(text) when is_binary(text), do: text
  def message(:no_linear_key), do: "There is no Linear key"
  def message(reason), do: reason |> inspect() |> String.slice(0, 300)

  @doc """
  The steps of a run for the page: the key, the name, the state, a text, and the counts of
  the projects. The last three steps of a review get their state from the projects.
  """
  def progress(task, run) do
    for {key, name} <- steps(task) do
      own = run && run.steps[key]
      items = if run && !read?(task) && key != "projects", do: run.items, else: []
      states = Enum.map(items, &item_state(&1, key, run))

      Map.merge(
        %{
          key: key,
          name: name,
          total: length(items),
          finished: Enum.count(states, &finished?/1),
          by_hand:
            Enum.count(items, &(&1.steps[key]["by_hand"] && &1.steps[key]["state"] != "tried"))
        },
        cond do
          own -> %{state: own["state"], text: own["text"]}
          items == [] -> %{state: if(run, do: empty(run), else: "waiting"), text: nil}
          true -> %{state: together(states), text: nil}
        end
      )
    end
  end

  @doc "A step that did not start waits only while its run is open."
  def item_state(item, key, run), do: get_in(item.steps, [key, "state"]) || empty(run)

  defp empty(%{state: "running"}), do: "waiting"
  defp empty(_), do: "skipped"

  defp finished?(state), do: state not in ["waiting", "running"]

  defp together(states) do
    cond do
      "running" in states -> "running"
      stopped = Enum.find(~w(stopped interrupted), &(&1 in states)) -> stopped
      "waiting" in states -> "waiting"
      true -> Enum.find(~w(failed problem done tried), "skipped", &(&1 in states))
    end
  end

  ## The projects of a review that the owner selected on the page

  @focus "focus"

  @doc """
  The saved choice of a task, or nil when `koba.json` decides. A choice is `%{"mode" => mode, "projects" => names}`.
  The mode "started" is the rule "all started projects", so a new project is in the next run. "list" has only
  its projects, "focus" has the projects in focus, and "none" has no project.
  """
  def choice(task_id) do
    case Repo.get(Setting, task_id) do
      %{choice: %{"mode" => _} = choice} -> choice
      _ -> nil
    end
  end

  @doc "Saves the choice of a task for each scheduled run. `nil` takes `koba.json` again."
  def save_choice(task, choice) do
    setting(task, DateTime.utc_now(:second))
    |> Ecto.Changeset.change(choice: choice && clean_choice(choice))
    |> Repo.update!()

    broadcast(task["id"])
    :ok
  end

  @doc "A choice with a known mode and with names as text, or nil."
  def clean_choice(%{"mode" => mode} = choice) when mode in ~w(started list focus none) do
    names =
      for name <- List.wrap(choice["projects"]), is_binary(name), name != "", uniq: true, do: name

    %{"mode" => mode, "projects" => if(mode == "list", do: Enum.sort(names), else: [])}
  end

  def clean_choice(_choice), do: nil

  @doc "The projects in focus. They are the same for all tasks."
  def focus, do: option(@focus, "projects", [])
  def save_focus(names), do: put_option(@focus, "projects", Enum.sort(Enum.uniq(names)))

  @doc "What a choice says in words."
  def choice_text(nil, task),
    do:
      if(task["projects"] == "open",
        do: "Each project that is not finished (koba.json)",
        else: "All started projects (koba.json)"
      )

  def choice_text(%{"mode" => "started"}, _task), do: "All started projects"
  def choice_text(%{"mode" => "none"}, _task), do: "No project"
  def choice_text(%{"mode" => "focus"}, _task), do: "The projects in focus (#{length(focus())})"

  def choice_text(%{"mode" => "list", "projects" => names}, _task),
    do:
      if(length(names) == 1, do: "Only #{hd(names)}", else: "#{length(names)} selected projects")

  @doc """
  The projects that the page can show for a task: those of the last runs, those of `koba.json`, and those of the
  choice. `known?` is false for a name that only the choice has: the project ended, or it has another name now.
  """
  def known_projects(task, choice \\ nil) do
    runs =
      from r in Run,
        where: r.task_id == ^task["id"],
        order_by: [desc: r.id],
        limit: 5,
        select: r.id

    last =
      Repo.all(from i in Item, where: i.run_id in subquery(runs), distinct: true, select: i.name)

    config = Workspace.config()

    listed =
      for entry <- config["repositories"],
          project <- Config.linear_projects(config, entry["repository"]),
          do: project["name"]

    known = Enum.uniq(last ++ listed)
    chosen = (choice || %{})["projects"] || []
    skipped = Enum.map(task["skip_projects"] || [], &String.downcase/1)

    for name <- Enum.sort_by(Enum.uniq(known ++ chosen ++ focus()), &String.downcase/1) do
      %{
        name: name,
        known?: name in known,
        focus?: name in focus(),
        skipped?: String.downcase(name) in skipped
      }
    end
  end

  @doc "About how long a run with this number of projects takes, in seconds, from the earlier runs. Or nil."
  def estimate(task_id, count) do
    runs =
      Repo.all(
        from r in Run,
          where: r.task_id == ^task_id and r.state == "done" and not is_nil(r.finished_at),
          order_by: [desc: r.id],
          limit: 20,
          preload: :items
      )

    each =
      for %{items: [_ | _] = items} = run <- runs,
          do: DateTime.diff(run.finished_at, run.started_at) / length(items)

    case Koba.Tasks.Watch.median(each) do
      nil -> nil
      seconds -> %{seconds: round(seconds * count), runs: length(each)}
    end
  end

  @doc "Starts a review for the Linear projects of one repository, with the first review of `koba.json`."
  def review_now(repository) do
    config = Workspace.config()
    names = for project <- Config.linear_projects(config, repository), do: project["name"]

    case {reviews(), names} do
      {[], _} -> {:error, "Add a review to tasks in koba.json first"}
      {_, []} -> {:error, "This repository has no Linear project in koba.json"}
      {[task | _], names} -> start(task, %{"mode" => "list", "projects" => names})
    end
  end

  @doc false
  def broadcast(what), do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, {:task_changed, what})
end
