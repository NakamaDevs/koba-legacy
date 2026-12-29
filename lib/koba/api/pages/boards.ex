defmodule Koba.Api.Pages.Boards do
  @moduledoc "Home and Tickets for `Koba.Api.Pages`, from the same functions as the pages."

  alias Koba.Api.{Answer, Size}

  alias Koba.{
    Board,
    Cleanup,
    Cycle,
    Delivery,
    Flow,
    Observer,
    Tasks,
    Trackers,
    Unplaced,
    Work,
    Workspace
  }

  @priorities %{1 => "urgent", 2 => "high", 3 => "medium", 4 => "low"}

  def home(fields) do
    choice = choice(fields)
    work = Answer.work()
    repo = fields["repository"]
    only = List.wrap(repo)
    report = Board.home_report() |> Board.scope(repo)
    board = Board.with_agents(report, work)
    home = Board.home(board, choice)
    filters = Map.put(fields, "repo", repo)
    latest = Delivery.last_steps(Enum.filter(report.names, &Board.selected?(&1, only)))
    results = Delivery.work(board.tickets, work.asking, choice, filters, Date.utc_today(), latest)
    closed = Cleanup.open_pulls(only, report.tickets)
    questions = Delivery.scoped(Answer.questions().questions, repo)
    unplaced = if only == [], do: Unplaced.report(report.tickets), else: %{count: 0, in_cycle: 0}
    workspace = Workspace.report()
    # The same list as the card "Since your last visit" of Home. A read saves no visit.
    changes = Delivery.Visit.changes(report.names, Delivery.Visit.mark())
    changed = Delivery.scoped(changes.rows, repo)

    summary = %{
      current_cycle: home.delivery.counts,
      last_visit: changes.since,
      changes: Enum.frequencies_by(changed, &Delivery.Visit.text(&1.kind)),
      view: results.filters["view"],
      matching: results.count,
      drafts: board.drafts.counts,
      read_at: board.read_at,
      # What is new or waits too long for the owner. The page people has the rest.
      people: people(),
      questions: Enum.count(work.asking, fn {{name, _}, _} -> Board.selected?(name, only) end),
      waiting: length(home.waiting),
      in_work: length(home.in_work),
      projects: length(home.projects),
      hidden: Cycle.hidden(board.tickets, choice.show),
      unplaced: unplaced.count,
      unplaced_in_cycle: unplaced.in_cycle,
      closed_with_pulls: length(closed),
      no_linear_key: Trackers.key_missing?(workspace.config),
      config_error: workspace.config_error,
      cycle: choice.show,
      order: choice.order
    }

    {:ok, summary,
     [
       {"changes", Size.part(changed, &change/1)},
       {"work", Size.part(results.rows, &result/1)},
       {"recent", Size.part(Delivery.recent(latest, filters))},
       {"priorities", Size.part(home.delivery.priorities)},
       {"old_drafts", Size.part(board.drafts.items)},
       {"questions", Size.part(questions)},
       {"waiting", Size.part(home.waiting, &waiting(&1, work))},
       {"projects", Size.part(home.projects, &project/1)},
       {"quiet", Size.part(home.quiet, &project/1)},
       {"in_work", Size.part(home.in_work, &ticket(&1, work))},
       {"closed_with_pulls", Size.part(closed, &closed/1)},
       {"cycles", Size.part(Cycle.sources(board.tickets), &cycle/1)},
       {"failed_reads", failed_reads(only)},
       {"stalls",
        Size.part(
          Koba.Work.Stalls.list(drafts: board.drafts.items, repository: repo),
          &Koba.Work.Stalls.view/1
        )}
     ]}
  end

  defp change(row),
    do: row |> Map.drop([:kind]) |> Map.put(:change, Delivery.Visit.text(row.kind))

  defp result(row) do
    row
    |> Map.drop([:ticket])
    |> Map.merge(
      Map.take(row.ticket, [:title, :number, :repository, :board_status, :url, :in_cycle])
    )
  end

  def tickets(fields) do
    choice = choice(fields)
    only = List.wrap(fields["repository"])
    work = Answer.work()
    report = Board.report(only)
    board = Board.with_agents(report, work)
    list = Board.list(board, choice)
    closed = Cleanup.open_pulls(only, report.tickets)
    done = Cleanup.report(only)
    workspace = Workspace.report()
    # They belong to no repository, so a selection never has them.
    none = %{count: 0, in_cycle: 0, groups: []}
    unplaced = if only == [], do: Unplaced.report(report.tickets), else: none
    rest = "read-tickets" |> Tasks.find() |> Tasks.rest()

    shown =
      if state = fields["state"],
        do: Enum.filter(list.shown, &(to_string(&1.finding.state) == state)),
        else: list.shown

    summary = %{
      read_at: board.read_at,
      open: length(board.tickets),
      shown: length(shown),
      waiting: length(list.waiting),
      hidden: Cycle.hidden(board.tickets, choice.show),
      unknown: only != [] and not Enum.any?(board.names, &Board.selected?(&1, only)),
      # The GitHub organizations where an agent gets the comments of each account. See `Koba.Trusted`.
      no_trusted_list:
        Koba.Trusted.without_list(
          Workspace.config(),
          for(%{name: name} <- board.repositories, do: name)
        ),
      unplaced: unplaced.count,
      unplaced_in_cycle: unplaced.in_cycle,
      closed_with_pulls: length(closed),
      done: %{
        tickets: length(done.tickets),
        kb: done.kb,
        safe_kb: done.safe_kb,
        read_at: done.read_at
      },
      read_now: rest && rest.text,
      no_linear_key: Trackers.key_missing?(workspace.config),
      config_error: workspace.config_error,
      cycle: choice.show,
      order: choice.order
    }

    {:ok, summary,
     [
       {"tickets", Size.part(shown, &ticket(&1, work))},
       {"waiting", Size.part(list.waiting, &waiting(&1, work))},
       {"repositories", Size.part(board.repositories, &repository/1)},
       {"cycles", Size.part(Cycle.sources(board.tickets), &cycle/1)},
       {"closed_with_pulls", Size.part(closed, &closed/1)},
       {"failed_reads", failed_reads(only)},
       {"unplaced",
        Size.part(for(g <- unplaced.groups, t <- g.tickets, do: {g, t}), &unplaced/1)},
       {"unplaced_projects",
        Size.part(for(%{project: %{}} = g <- unplaced.groups, do: g), &unplaced_project/1)},
       {"done", Size.part(done.tickets, &left/1)},
       {"done_other", Size.part(done.other, &left/1)},
       {"shared", Size.part(done.shared, &%{name: &1["name"], kb: &1["kb"]})}
     ]}
  end

  defp people do
    home = Koba.People.home()

    %{
      assigned: home.assigned,
      problems: home.problems,
      items:
        for item <- Enum.take(home.items, 20) do
          item
          |> Map.take(~w(kind repository number title url)a)
          |> Map.put(:why, Enum.map(item.flags, &Koba.People.flag/1))
        end
    }
  end

  # The last good tickets of these repositories stay. The run of the task has the reason.
  defp failed_reads(only) do
    Observer.failures()
    |> Enum.filter(&Board.selected?(&1.repository, only))
    |> Size.part(&Map.take(&1, [:repository, :failed_at, :reason]))
  end

  # The defaults are those of the page.
  defp choice(fields) do
    first = Workspace.config()["first_view"] || "current"

    %{
      show: if((fields["cycle"] || first) == "all", do: :all, else: :current),
      order: if(fields["order"] == "date", do: :date, else: :priority)
    }
  end

  @doc "One line of a list of tickets."
  def ticket(ticket, work) do
    run = Work.of(work.active, ticket)
    {merged, pulls} = Enum.split_with(ticket.pulls, &(&1.state == :merged))

    ticket
    |> Answer.about(Work.step(work.active, ticket))
    |> Map.merge(%{
      agent: run && run.state,
      question: Work.of(work.asking, ticket) != nil,
      priority: @priorities[ticket.priority],
      due: ticket.due,
      in_cycle: ticket.in_cycle,
      outside_because: if(ticket.in_cycle == false, do: Cycle.reason(ticket)),
      pulls:
        for(pull <- pulls, pull.state != :not_found, do: pull |> pull() |> Map.delete(:title)),
      merged_pulls: length(merged),
      place: ticket.place && Flow.text(ticket.place),
      local_work:
        for(
          item <- ticket.work,
          do: %{
            commits: item["commits"],
            changes: item["changes"],
            branch: item["branch"],
            worktree: item["folder"] != nil
          }
        )
    })
  end

  defp waiting(ticket, work) do
    ticket
    |> ticket(work)
    |> Map.merge(%{
      whose: ticket.whose,
      repositories: ticket.repositories,
      quote: ticket.finding.quote,
      source_url: ticket.finding.source_url,
      since: ticket.finding.since
    })
  end

  defp pull(pull),
    do: Map.take(pull, [:repository, :number, :title, :url, :state, :reasons, :signs])

  defp project(project) do
    project
    |> Map.take([
      :name,
      :open,
      :shown,
      :started,
      :in_work,
      :waiting,
      :waiting_outside
    ])
    |> Map.merge(%{states: Map.new(project.states), cycles: project.sources})
  end

  defp repository(repository),
    do: %{
      name: repository.name,
      open: repository.open,
      started: repository.active,
      waiting: repository.waiting,
      in_work: repository.in_work
    }

  defp cycle(item), do: Map.put(item.source, "repositories", item.repositories)
  defp closed(ticket), do: %{ticket | pulls: Enum.map(ticket.pulls, &pull/1)}
  defp unplaced({group, ticket}), do: Map.put(ticket, :project, group.project["name"])

  defp unplaced_project(group),
    do: %{project: group.project["name"], tickets: length(group.tickets), koba_json: group.text}

  defp left(group) do
    {verdict, reasons} = group.verdict

    group
    |> Map.take([:repository, :number, :title, :url, :closed_on, :kb, :build_kb])
    |> Map.merge(%{
      clean_up: verdict,
      reasons: reasons,
      worktrees: Enum.count(group.items, & &1["folder"]),
      branches: Enum.map(group.items, & &1["branch"])
    })
  end
end
