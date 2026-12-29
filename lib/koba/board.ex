defmodule Koba.Board do
  @moduledoc """
  The open tickets of all repositories, or of a selection.

  Names of repositories compare without case, as on GitHub.
  """

  alias Koba.{Cleanup, Cycle, Observer, Pulls, Work, Workspace}
  alias Koba.Tickets.{Finding, Progress}
  alias Koba.Work.Scope

  @doc """
  `only` is a list of repository names. An empty list means all. The states are from the last read
  of the tracker. `with_agents/2` adds the agents, and says what waits for the owner.
  """
  def report(only \\ []), do: report(only, Pulls.index())

  def home_report do
    {index, drafts} = Pulls.for_home()
    Map.put(report([], index), :drafts, drafts)
  end

  @doc "Project the cached reads into the selected repository before grouping shared tickets."
  def scope(board, repo) when repo in [nil, ""], do: board

  def scope(board, repo) do
    # One repository, or the repositories of a group with "," between them.
    names = String.split(repo, ",", trim: true)
    projects = Enum.filter(board.repositories, &selected?(&1.name, names))

    %{
      board
      | tickets: Enum.filter(board.tickets, &selected?(&1.repository, names)),
        repositories: projects,
        read_at: projects |> Enum.map(& &1.read_at) |> Enum.min(DateTime, fn -> nil end),
        drafts: Koba.Delivery.draft_scope(board.drafts, repo)
    }
  end

  defp report(only, index) do
    local = Workspace.local_tickets()
    all = Observer.reads()

    shown =
      for read <- all, selected?(read.name, only) do
        %{read | tickets: Workspace.with_progress(read.name, read.tickets, local, index)}
      end

    tickets = shown |> Enum.flat_map(& &1.tickets) |> Cycle.mark()

    %{
      names: Enum.map(all, & &1.name),
      repositories: Enum.map(shown, &summary/1),
      tickets: tickets,
      # The oldest read: each ticket on the page is at least as new.
      read_at: shown |> Enum.map(& &1.read_at) |> Enum.min(DateTime, fn -> nil end)
    }
  end

  def ticket(repository, number) do
    with {:ok, ticket} <- Observer.ticket(repository, number) do
      [ticket] = Workspace.with_progress(repository, [ticket])
      {:ok, closed(ticket)}
    end
  end

  @doc "When a ticket was closed, or nil when it is open or when Koba does not know it."
  def closed_at(repository, number) do
    open? = Enum.any?(Observer.report(repository).tickets, &(&1.number == number))
    if !open?, do: Cleanup.closed_at(repository, number)
  end

  # A read of all tickets has only the open ones, so the saved state of a closed one is old. The list of the closed
  # ones can also be old: an issue can open again.
  defp closed(ticket) do
    if closed_at = closed_at(ticket.repository, ticket.number) do
      finding = %Finding{
        state: :done,
        rule: "issue_closed",
        quote: "The issue is closed.",
        source_url: ticket.url,
        since: closed_at
      }

      %{ticket | finding: finding, step: Progress.step(20, "The issue is closed.")}
    else
      ticket
    end
  end

  @doc """
  The report with the state of each agent, for a page. `work` is the map of `KobaWeb.WorkHook`. It
  changes at once, and the report changes only with a read of the tracker.
  """
  def with_agents(board, work) do
    tickets = Enum.map(board.tickets, &with_agent(&1, work))
    waiting = Enum.filter(tickets, &(&1.finding.waiting_for == :person))
    counts = Enum.frequencies_by(waiting, & &1.repository)

    Map.merge(board, %{
      tickets: tickets,
      waiting: one_each(waiting),
      repositories:
        Enum.map(board.repositories, &Map.put(&1, :waiting, Map.get(counts, &1.name, 0)))
    })
  end

  @doc "What Home shows of a board with agents. `choice` has `show` and `order` of `Koba.Cycle`."
  def home(board, %{show: show, order: order}) do
    {projects, quiet} =
      board
      |> Cycle.projects(show, order)
      |> Enum.split_with(&(&1.planned? or &1.active > 0 or &1.in_work > 0))

    %{
      delivery: Koba.Delivery.cycle(board.tickets),
      waiting: board.waiting |> Cycle.show(show) |> Cycle.sort_waiting(order),
      in_work:
        board.tickets
        |> Cycle.show(show)
        |> Enum.filter(&(in_work?(&1) and &1.finding.waiting_for != :person))
        |> Cycle.sort(order),
      projects: projects,
      quiet: quiet
    }
  end

  @doc "The two lists of Tickets for a board with agents."
  def list(board, %{show: show, order: order}) do
    %{
      shown: board.tickets |> Cycle.show(show) |> Cycle.sort(order),
      waiting: board.waiting |> Cycle.show(show) |> Cycle.sort_waiting(order)
    }
  end

  # A ticket of Linear can be in more than one repository. Mine are first, and then the priority decides.
  defp one_each(waiting) do
    repositories = Enum.group_by(waiting, & &1.url, & &1.repository)

    waiting
    |> Enum.map(
      &Map.merge(&1, %{whose: whose(&1), repositories: Enum.sort(repositories[&1.url])})
    )
    |> Cycle.sort_waiting(:priority)
    |> Enum.uniq_by(& &1.url)
  end

  # Only the owner of this Koba can answer its agents.
  defp whose(%{finding: %{rule: "agent_" <> _}}), do: :agent
  defp whose(ticket), do: ticket.assigned

  @doc "The place of a group in \"Waiting for you\"."
  def rank(whose) when whose in [:agent, :me], do: 0
  def rank(:other), do: 2
  def rank(_), do: 1

  @doc """
  The ticket with the state of its agent. Each place gets its state here. A ticket that is done stays done,
  and only a run that goes on is first. See `docs/specs/k90-one-true-state.md`.
  """
  def with_agent(ticket, work) do
    asking = Work.of(work.asking, ticket)
    active = Work.of(work.active, ticket)

    cond do
      ticket.finding.state == :done and not Work.goes_on?(active, ticket.finding.since) ->
        ticket

      # The program of this agent can have an end, and its question is still open.
      asking ->
        %{ticket | finding: agent(:decision, asking.run, nil)}

      active ->
        finding = agent(Work.phase(active, []), active, step(work, ticket))
        %{ticket | finding: counted(finding, active, ticket)}

      true ->
        ticket
    end
  end

  defp counted(%{state: :run_ended_ticket_open} = finding, run, ticket) do
    text =
      case length(Scope.open(run, ticket)) do
        1 -> "All steps ended. 1 criterion is open."
        count -> "All steps ended. #{count} criteria are open."
      end

    %{finding | quote: text}
  end

  defp counted(finding, _run, _ticket), do: finding

  # The same step as on the page.
  defp step(work, ticket) do
    step = Work.step(work.active, ticket)
    (step && step.number) || 1
  end

  defp agent(phase, run, step) do
    {rule, state, waiting_for, text} =
      case phase do
        :decision ->
          {"agent_question", :waiting_answer, :person, "The agent has an open question."}

        :done ->
          {"agent_done", :done, nil, "Each criterion has a proof. You can close the issue."}

        :open ->
          {"agent_open", :run_ended_ticket_open, :person, nil}

        :works ->
          text =
            if Work.queued?(run),
              do: run.message || "Step #{step} is in the queue.",
              else: "The agent works at step #{step}."

          {"agent_step", Progress.state(step), :agent, text}

        # A pause is a decision of the owner or of a program. It is not a stop. See #159.
        :pausing ->
          {"agent_step", Progress.state(step), :agent,
           "The agent of step #{step} pauses. Koba ends its programs."}

        :paused ->
          {"agent_step", Progress.state(step), :person,
           "The agent is paused at step #{step}. \"Continue\" starts it again."}

        :set_aside ->
          {"agent_step", Progress.state(step), :person,
           "The ticket is set aside at step #{step}. \"Bring back\" puts it in the queue again."}

        _ ->
          {"agent_step", Progress.state(step), :person,
           "The agent stopped at step #{step}, without a question."}
      end

    %Finding{
      state: state,
      rule: rule,
      quote: text,
      since: run.changed_at,
      waiting_for: waiting_for
    }
  end

  def selected?(_name, []), do: true
  def selected?(nil, _only), do: false
  def selected?(name, only), do: String.downcase(name) in Enum.map(only, &String.downcase/1)

  @doc "A sort key: APP-9 is before APP-10."
  def order(number) when is_integer(number), do: {"", number}

  def order(number) do
    [team, number] = String.split(number, "-")
    {team, String.to_integer(number)}
  end

  @doc "Nothing shows that somebody started this ticket."
  def idle?(ticket), do: match?(%{number: 1}, ticket.step)

  @doc "Work on this computer that no stage has."
  def in_work?(ticket), do: Enum.any?(ticket.work, &(&1["commits"] + &1["changes"] > 0))

  defp summary(repository) do
    tickets = repository.tickets

    %{
      name: repository.name,
      read_at: repository.read_at,
      open: length(tickets),
      active: Enum.count(tickets, &(not idle?(&1))),
      in_work: Enum.count(tickets, &in_work?/1)
    }
  end
end
