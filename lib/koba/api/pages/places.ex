defmodule Koba.Api.Pages.Places do
  @moduledoc """
  The repositories, one ticket, the agents, the plans, the computers, and the sessions for `Koba.Api.Pages`,
  from the same functions as the pages.
  """

  alias Koba.Api.{Answer, Size}
  alias Koba.Computers.{Connections, Inventory}

  alias Koba.{
    Board,
    Computers,
    Config,
    Instructions,
    Notices,
    Observer,
    Planner,
    Relations,
    Sessions,
    SignIn,
    Work,
    Workspace
  }

  alias Koba.Tasks.Catalog
  alias Koba.Inspection.Location
  alias Koba.Work.{Capacity, Heavy, History, Models, Queue}

  # The most plans, and the most notifications, that the page has.
  @plans 20
  @notices 200

  def ticket(%{"repository" => repository, "number" => number}) do
    with {:ok, answer} <- Answer.ticket(repository, number),
         {:ok, ticket} <- Board.ticket(repository, Answer.number(number)) do
      {steps, run} = Map.pop(answer.run || %{}, :steps)
      runs = Work.runs(repository, ticket.number)
      history = History.read(runs)
      outcome = Koba.Delivery.Outcome.for_ticket(ticket, history)
      checks = if outcome.workflow, do: outcome.workflow.steps, else: []
      destinations = if is_list(outcome.targets), do: outcome.targets, else: []

      artifacts =
        for row <- history,
            item <- row.items,
            do: Map.merge(item, %{attempt_id: row.id, run_id: row.run_id, step: row.step})

      summary =
        answer
        |> Map.drop([:pulls, :questions, :earlier_runs, :closed_questions])
        |> Map.put(:outcome, Map.take(outcome, [:last, :recovered]))
        |> Map.put(:checks, outcome.workflow && Map.drop(outcome.workflow, [:steps]))
        |> Map.put(:delivery_unavailable, outcome.targets == :invalid)
        |> Map.put(:rex_location, if(run = List.first(runs), do: Location.read(run)))
        |> Map.put(
          :run,
          if(answer.run, do: Map.put(run, :message, List.first(runs) && hd(runs).message))
        )

      {:ok, summary,
       [
         {"questions", Size.part(answer.questions)},
         {"steps", Size.part(steps || [])},
         {"pulls", Size.part(answer.pulls)},
         {"earlier_runs", Size.part(answer.earlier_runs)},
         {"history", Size.part(history, &Map.delete(&1, :items))},
         {"artifacts", Size.part(artifacts)},
         {"checks", Size.part(checks)},
         {"destinations", Size.part(destinations)},
         {"local_work", Size.part(ticket.work, &local_work/1)}
       ]}
    else
      _ -> {:error, :not_found}
    end
  end

  defp local_work(work),
    do: %{
      branch: work["branch"],
      worktree: work["folder"] != nil,
      commits: work["commits"],
      changes: work["changes"]
    }

  def repositories(_fields) do
    report = Workspace.report()
    counts = Observer.counts()

    summary = %{
      totals: report.totals,
      local_read_at: report.local_read_at,
      github_read_at: report.github_read_at,
      no_github_account: report.no_owners?,
      config_error: report.config_error
    }

    {:ok, summary, [{"repositories", Size.part(report.repositories, &repository(&1, counts))}]}
  end

  defp repository(row, counts) do
    count = row.repository && counts[String.downcase(row.repository)]

    %{
      name: row.name,
      repository: row.repository,
      url: row.url,
      commits: row.commits,
      issues: row.issues,
      linear_tickets: if(row.linear_projects != [] and count != nil, do: count.linear),
      linear_projects: Enum.map(row.linear_projects, & &1["name"]),
      pulls: row.pulls,
      worktrees: row.worktrees,
      last_activity: row.last_activity,
      submodule: row.submodule?,
      meta: row.meta?,
      only_on_github: not row.local?,
      archived: row.archived?
    }
  end

  def map(_fields) do
    report = Workspace.report()
    groups = Relations.groups(report.repositories, report.config)
    counts = Observer.counts()

    relations = for group <- groups, edge <- group.edges, do: edge

    nodes =
      for {group, index} <- Enum.with_index(groups, 1), node <- group.nodes do
        count = counts[String.downcase(node.name)]

        %{
          group: index,
          repository: node.name,
          open: count && count.github + count.linear,
          linear_projects:
            report.config |> Config.linear_projects(node.name) |> Enum.map(& &1["name"])
        }
      end

    {:ok, %{groups: length(groups), config_error: report.config_error},
     [
       {"relations", Size.part(relations, &Map.take(&1, [:from, :to, :kind, :why]))},
       {"repositories", Size.part(nodes)}
     ]}
  end

  def repository_tasks(fields) do
    all = Catalog.all()
    only = fields["repository"]

    rows =
      all
      |> Enum.filter(&(only == nil or String.downcase(&1.repository) == String.downcase(only)))
      |> Catalog.search(fields["text"] || "")

    tasks = for row <- rows, task <- row.tasks, do: {row.repository, task}

    summary = %{
      repositories: length(rows),
      tasks: length(tasks),
      all_repositories: length(all),
      with_checks: Enum.count(all, &checks?/1)
    }

    {:ok, summary,
     [
       {"repositories",
        Size.part(rows, fn row ->
          %{
            repository: row.repository,
            tasks: length(row.tasks),
            commit: row.commit,
            committed_at: row.committed_at,
            error: row.error
          }
        end)},
       {"tasks",
        Size.part(tasks, fn {repository, task} ->
          task
          |> Map.take(~w(name description source depends code))
          |> Map.put("repository", repository)
        end)}
     ]}
  end

  defp checks?(row), do: Enum.any?(row.tasks, &(&1["name"] == "checks"))

  def plan(fields) do
    only = List.wrap(fields["repository"])
    plans = if only == [], do: Planner.plans([], @plans), else: Planner.plans(only)
    items = for plan <- plans, item <- plan.items, do: {plan, item}

    {:ok, %{plans: length(plans), items: length(items), config_error: Workspace.config_error()},
     [
       {"plans",
        Size.part(plans, fn plan ->
          plan
          |> Map.take([:id, :repository, :prompt, :state, :message, :cost, :created_at])
          |> Map.put(:items, length(plan.items))
        end)},
       {"items",
        Size.part(items, fn {plan, item} ->
          item
          |> Map.take([:id, :title, :state, :spec, :parts, :written_for, :error, :number, :url])
          |> Map.merge(%{plan: plan.id, repository: plan.repository, plan_text: item.plan_text})
        end)},
       {"repositories",
        Size.part(Enum.filter(Planner.repositories(), &Board.selected?(&1, only)))}
     ]}
  end

  def agents(_fields) do
    asking = Work.asking()
    setting = Work.setting()
    runs = Work.last()

    server? = Koba.ServerMode.on?()
    # On a server, the page has no heavy steps, because no agent works there.
    working = if server?, do: [], else: Heavy.working()
    waiting = if server?, do: [], else: Heavy.waiting()

    capacity =
      if !server?, do: Capacity.summary(Heavy.measure(), Heavy.limits(setting), working, waiting)

    queue = if !server?, do: Queue.view()

    summary = %{
      active: map_size(Work.active()),
      questions: map_size(asking),
      default_place: setting.place,
      default_server: setting.server,
      heavy_places: capacity && capacity.maximum,
      capacity: capacity,
      heavy_working: length(working),
      heavy_waiting: length(waiting),
      load: capacity && capacity.load,
      load_limit: capacity && capacity.load_limit,
      server: server?,
      queue: queue && Queue.state_text(queue),
      queue_capacity: queue && queue.capacity,
      queue_cost_today: queue && queue.cost,
      queue_cost_limit: queue && queue.limit
    }

    waits = Enum.map(waiting, &{&1, &1.step})

    heavy =
      for {state, steps} <- [works: working, waits: waits], {run, step} <- steps do
        %{
          state: state,
          repository: run.repository,
          number: Answer.number(run.number),
          step: step,
          server: run.server,
          reason: if(state == :waits, do: run.message)
        }
      end

    {:ok, summary,
     [
       {"agents",
        Size.part(runs, fn run ->
          asked = Work.of(asking, run)

          run
          |> Answer.run()
          |> Map.merge(%{
            repository: run.repository,
            number: Answer.number(run.number),
            title: run.title,
            message: run.message,
            place: run.place,
            server: run.server,
            question: asked != nil and asked.run.id == run.id
          })
        end)},
       {"queue", Size.part(queue_lines(queue))},
       {"heavy_steps", Size.part(heavy)}
     ]}
  end

  defp queue_lines(nil), do: []

  # In the order of the page.
  defp queue_lines(queue) do
    Enum.map(queue.works, &queue_line(&1.line, "works", Queue.work_text(&1.line, &1.run))) ++
      Enum.map(queue.waits, &queue_line(&1.line, "waits", &1.text)) ++
      Enum.map(queue.ended, &queue_line(&1, "ended", Queue.end_text(&1)))
  end

  defp queue_line(line, state, text) do
    %{
      state: state,
      repository: line.repository,
      number: Answer.number(line.number),
      title: line.title,
      due: line.due,
      after: line.after && Answer.number(line.after),
      text: text
    }
  end

  @doc "Only reads: a notification that is new stays new."
  def notifications(fields) do
    state = fields["state"] || "open"
    config = Workspace.config()
    # On a server, the page has no setting for Discord.
    projects = if Koba.ServerMode.on?(), do: [], else: Notices.Discord.projects()
    notices = if state == "done", do: Notices.done(@notices), else: Notices.open(@notices)

    summary = %{
      state: state,
      open: Notices.open_count(),
      discord_problem: Koba.Tasks.Publisher.problem(config),
      messages_have_links: get_in(config, ["discord", "page"]) != nil
    }

    {:ok, summary,
     [
       {"notifications", Size.part(notices, &notice/1)},
       {"discord", Size.part(projects, &project/1)}
     ]}
  end

  defp notice(notice) do
    notice
    |> Map.take(
      ~w(id kind source title text path state count repository rex first_at last_at done_at)a
    )
    |> Map.merge(%{
      number: notice.number && Answer.number(notice.number),
      delivery: delivery(notice.message),
      failed_answer: if(match?(%{state: "failed"}, notice.answer), do: delivery(notice.answer))
    })
  end

  defp delivery(nil), do: nil

  defp delivery(message) do
    %{
      state: message.state,
      error: message.error,
      delivered_at: message.delivered_at,
      url: if(message.state == "delivered", do: Notices.Discord.link(message))
    }
  end

  defp project(project) do
    {kind, thread} =
      case project.place do
        {:thread, name} -> {"thread", name}
        :feed -> {"feed", nil}
        nil -> {nil, nil}
      end

    %{
      repository: project.repository,
      on: project.on?,
      private: project.private?,
      place: kind,
      thread: thread
    }
  end

  def models(_fields) do
    setting = Work.setting()

    {:ok,
     %{
       after_a_failure: setting.models["better"],
       short_reviews: setting.short_reviews,
       server: Koba.ServerMode.on?()
     },
     [
       {"models",
        Size.part(Models.places(), fn place ->
          %{step: place.name, model: setting.models[place.key], simple: place.simple?}
        end)},
       {"costs", Size.part(Models.report(), &Map.delete(&1, :key))}
     ]}
  end

  # As on the page, a repository that Koba does not know is an error, and not the list for all.
  def steps(fields) do
    name = fields["repository"]
    known = name && Enum.find(Observer.names(), &(String.downcase(&1) == String.downcase(name)))

    cond do
      name == nil -> {:ok, %{repository: nil}, instructions(Work.Steps.list(), [])}
      known == nil -> {:error, :not_found}
      true -> own_steps(known)
    end
  end

  defp own_steps(repository) do
    case Instructions.read(repository) do
      {:ok, %{parent: parent, children: children, note: note} = files} ->
        rules = if note, do: [], else: Instructions.rules(files)
        steps = Work.Steps.list(repository, List.wrap(parent) ++ children)
        {:ok, %{repository: repository, note: note, error: nil}, instructions(steps, rules)}

      {:error, message} ->
        {:ok, %{repository: repository, note: nil, error: message},
         instructions(Work.Steps.list(repository), [])}
    end
  end

  defp instructions(steps, rules),
    do: [
      {"steps",
       Size.part(steps, fn step ->
         step
         |> Map.take([:number, :name, :instructions, :from, :skipped])
         |> Map.merge(%{agents_skip_it: step.skip?, files: Enum.map(step.files, &file/1)})
       end)},
      {"rules", Size.part(rules, &file/1)}
    ]

  defp file(file), do: Map.take(file, [:path, :part, :kind, :program, :text])

  def computers(_fields) do
    computers = Computers.list()
    connected = Connections.list()

    {:ok, %{computers: length(computers), connected: length(connected)},
     [
       {"computers", Size.part(computers, &computer(&1, connected))},
       {"targets", Size.part(Inventory.rows(computers, connected))}
     ]}
  end

  def computer(%{"id" => id}) do
    case Computers.get(id) do
      nil ->
        {:error, :not_found}

      computer ->
        clones = if computer.state, do: computer.state.clones, else: []
        # A folder here starts at a name of the file of the computer, and not at its root.
        {:ok, computer(computer, Connections.list()), [{"clones", Size.part(clones)}]}
    end
  end

  # Never the hash of the key.
  defp computer(computer, connected) do
    state = computer.state

    %{
      id: computer.id,
      name: computer.name,
      connected: computer.id in connected,
      last_seen_at: computer.last_seen_at,
      version: state && state.version,
      rex: state && state.rex,
      read_at: state && state.read_at,
      clones: state && length(state.clones),
      worktrees: state && state.clones |> Enum.map(&length(&1["worktrees"])) |> Enum.sum()
    }
  end

  def sessions(fields) do
    only = fields["repository"]
    shown = Enum.filter(Sessions.repositories(), &(only in [nil, &1.repository]))
    total = shown |> Enum.map(& &1.sessions) |> Enum.sum()

    summary = %{
      read_at: Sessions.read_at(),
      sessions: total,
      unread: shown |> Enum.map(& &1.unread) |> Enum.sum()
    }

    {:ok, summary,
     [
       {"sessions",
        %{
          total: total,
          read: fn from, count ->
            only |> Sessions.list(from + count) |> Enum.drop(from) |> Enum.map(&about/1)
          end
        }},
       {"repositories",
        Size.part(shown, fn row ->
          row
          |> Map.take([:repository, :sessions, :unread, :problems, :error, :legacy, :read_at])
          |> Map.put(:absent_checkpoints, length(row.absent))
        end)}
     ]}
  end

  def session(%{"id" => id}) do
    case Sessions.get(id) do
      nil ->
        {:error, :not_found}

      session ->
        checkpoints =
          Size.part(Sessions.checkpoints(session), fn checkpoint ->
            checkpoint
            |> Map.take([:checkpoint, :time])
            |> Map.merge(%{
              files: length(checkpoint.files || []),
              commits: Enum.map(checkpoint.commits, &Map.take(&1, [:sha, :tickets]))
            })
          end)

        {:ok, about(session), [{"checkpoints", checkpoints}]}
    end
  end

  # The title is a text of the transcript, so it is not here.
  defp about(session) do
    session
    |> Map.take([
      :id,
      :repository,
      :agent,
      :model,
      :branch,
      :started_at,
      :last_at,
      :checkpoints,
      :tokens,
      :counts,
      :problem
    ])
  end

  def sign_ins(_fields) do
    tries = SignIn.list()
    good = Enum.count(tries, &(&1.result == "signed_in"))
    {:ok, %{good: good, other: length(tries) - good}, [{"tries", Size.part(tries)}]}
  end
end
