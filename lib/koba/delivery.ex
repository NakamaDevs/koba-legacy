defmodule Koba.Delivery do
  @moduledoc "Current priorities and draft pull requests from the same saved reads as Home. See K60."

  import Ecto.Query, only: [from: 2, subquery: 1]
  alias Koba.{Cycle, Pulls, Repo}
  alias Koba.Work.{Attempt, Run}

  @priority %{1 => "Urgent", 2 => "High", 3 => "Medium", 4 => "Low"}
  @active ~w(clarifying building verifying releasing accepting)a

  def cycle(tickets) do
    {current, other} = Enum.split_with(tickets, &(&1.in_cycle == true))

    current =
      current
      |> Cycle.sort(:priority)
      |> Enum.sort_by(&{&1.finding.state == :done, &1.priority || 5, not attention?(&1)})
      |> Enum.uniq_by(& &1.url)

    confirmed = MapSet.new(current, & &1.url)
    unknown = for t <- other, t.in_cycle == nil, t.url not in confirmed, uniq: true, do: t.url

    counts = %{
      total: length(current),
      unknown: length(unknown),
      attention: Enum.count(current, &attention?/1),
      active: Enum.count(current, &(&1.finding.state in @active and not attention?(&1)))
    }

    priorities = for t <- current, t.finding.state != :done, do: priority(t)
    %{counts: counts, priorities: priorities}
  end

  defp attention?(%{finding: %{state: :done}}), do: false

  defp attention?(%{finding: finding}),
    do: finding.waiting_for == :person or finding.state in [:blocked, :stale, :waiting_answer]

  defp priority(ticket) do
    %{
      repository: ticket.repository,
      number: ticket.number,
      title: ticket.title,
      url: ticket.url,
      priority: @priority[ticket.priority] || "No priority",
      due: ticket.due,
      assigned: ticket.assigned,
      state: ticket.finding.state,
      attention: attention?(ticket),
      next: action(ticket.finding)
    }
  end

  defp action(%{state: :blocked}), do: "Work blocked"
  defp action(%{state: :stale}), do: "No recent activity"
  defp action(%{state: :waiting_answer}), do: "Needs your answer"
  defp action(%{state: :accepting} = finding), do: Koba.Tickets.Finding.text(finding)
  defp action(%{waiting_for: :person}), do: "Waiting for a reply"
  defp action(%{waiting_for: :agent}), do: "Agent working"
  defp action(%{waiting_for: :check}), do: "Checks pending"
  defp action(%{waiting_for: :issue}), do: "Waiting on another issue"
  defp action(%{waiting_for: :external}), do: "Waiting for confirmation"
  defp action(%{waiting_for: :deploy}), do: "Deployment pending"
  defp action(%{waiting_for: :release}), do: "Release pending"
  defp action(%{state: :new}), do: "Not started"
  defp action(%{state: :clarifying}), do: "Defining scope"
  defp action(%{state: :building}), do: "Building"
  defp action(%{state: :verifying}), do: "Running tests"
  defp action(%{state: :releasing}), do: "Releasing"
  defp action(_), do: "No recent result"

  @views [
    {"focus", "Focus"},
    {"high", "High priority"},
    {"due", "Due soon"},
    {"attention", "Stuck"},
    {"decisions", "Decisions"},
    {"active", "In progress"},
    {"all", "All"}
  ]

  def views, do: Enum.map(@views, &elem(&1, 0))
  def view?(value), do: value in views()

  @doc "Only allow filter keys and scalar values in a work link."
  def filters(params) do
    view =
      if view?(params["view"]), do: params["view"], else: "focus"

    for {key, size} <- [{"repo", 2_000}, {"q", 160}, {"item", 320}],
        value = params[key],
        is_binary(value),
        value != "",
        into: %{"view" => view},
        do: {key, String.slice(value, 0, size)}
  end

  def item(ticket), do: "#{ticket.repository}/#{ticket.number}"

  @doc "Index the saved tickets by repository and issue. A row is an action on one clone."
  def work(tickets, asking, choice, params, today, latest \\ %{}) do
    filters = filters(params)
    terms = String.split(String.downcase(filters["q"] || ""))
    scope = scoped(tickets, filters["repo"])

    matches =
      scope
      |> Cycle.show(choice.show)
      |> Enum.reject(&(&1.finding.state == :done))
      |> Enum.filter(&match_text?(&1, terms))
      |> Cycle.sort(choice.order)
      |> rank(choice.order)
      |> Enum.map(&row(&1, asking, today, Koba.Work.of(latest, &1)))

    counts = for {key, label} <- @views, do: {key, label, Enum.count(matches, &(key in &1.views))}
    rows = matches |> Enum.filter(&(filters["view"] in &1.views)) |> owner_first()
    selected = Enum.find(rows, &(&1.item == filters["item"]))
    # A new result can move the open ticket out of this list. The repository limit still applies.
    pinned = if !selected && filters["item"], do: Enum.find(scope, &(item(&1) == filters["item"]))

    archived = if !selected && !pinned && filters["item"], do: saved_ticket(filters)

    current = pinned || archived

    %{
      count: length(rows),
      rows: rows,
      views: counts,
      outside: current != nil,
      archived: archived != nil,
      reason: current && outside_reason(current, archived, scope, choice, terms),
      selected:
        selected || (current && row(current, asking, today, Koba.Work.of(latest, current))),
      filters: filters
    }
  end

  # The tickets that wait for the owner are one group, before the tickets that an agent has (#75). The
  # first row of each group has the title of the group.
  defp owner_first(rows) do
    case Enum.split_with(rows, & &1.for_owner) do
      {[], _} ->
        rows

      {[first | owner], rest} ->
        title = "Waits for you · #{length(owner) + 1}"

        [%{first | group: title} | owner] ++
          case rest do
            [] -> []
            [next | others] -> [%{next | group: "Other tickets · #{length(rest)}"} | others]
          end
    end
  end

  @doc "The repository and the number in the item of a work link, or nil."
  def parse_item(item) do
    with [_, repository, number] <- Regex.run(~r"\A([^/\s]+/[^/\s]+)/([^/\s]+)\z", item || "") do
      {repository, Koba.Api.Answer.number(number)}
    end
  end

  # An issue that closed leaves the open tickets, but Koba still has it. The repository limit applies.
  defp saved_ticket(filters) do
    with {repository, number} <- parse_item(filters["item"]),
         true <- filters["repo"] in [nil, "", repository],
         {:ok, ticket} <- Koba.Board.ticket(repository, number) do
      ticket
    else
      _ -> nil
    end
  end

  defp outside_reason(ticket, archived, scope, choice, terms) do
    cond do
      archived -> :closed
      ticket.finding.state == :done -> :done
      item(ticket) not in Enum.map(Cycle.show(scope, choice.show), &item/1) -> :cycle
      not match_text?(ticket, terms) -> :search
      true -> :view
    end
  end

  def recent(latest, filters) do
    terms = String.split(String.downcase(filters["q"] || ""))

    latest
    |> Map.values()
    |> scoped(filters["repo"])
    |> Enum.filter(&(&1.finished_at && &1.summary not in [nil, ""] && match_text?(&1, terms)))
    |> Enum.sort_by(& &1.attempt)
    |> Enum.sort_by(& &1.finished_at, {:desc, DateTime})
    |> Enum.take(4)
    |> Enum.map(&Map.put(&1, :item, item(&1)))
  end

  def scoped(tickets, repo) when repo in [nil, ""], do: tickets

  # The filter has one repository, or the repositories of a group with "," between them. See `Koba.Groups`.
  def scoped(tickets, repo) do
    names = String.split(repo, ",", trim: true)
    Enum.filter(tickets, &(&1.repository in names))
  end

  defp rank(items, :date), do: items
  defp rank(items, :priority), do: Enum.sort_by(items, &{&1.priority || 5, not attention?(&1)})

  defp match_text?(_ticket, []), do: true

  defp match_text?(t, terms) do
    number = if is_integer(t.number), do: "##{t.number}", else: t.number
    text = String.downcase("#{t.repository} #{number} #{t.title}")
    Enum.all?(terms, &String.contains?(text, &1))
  end

  @doc "One projected result per ticket. Do not read terminal output, prompts or complete agents."
  def last_steps([]), do: %{}

  def last_steps(repositories) do
    names = Enum.map(repositories, &String.downcase/1)

    recent =
      from r in Run,
        where: fragment("lower(?)", r.repository) in ^names,
        distinct: [fragment("lower(?)", r.repository), r.number],
        order_by: [desc: is_nil(r.finished_at), desc: r.started_at, desc: r.id],
        select: %{id: r.id, repository: r.repository, number: r.number, title: r.title}

    rows =
      Repo.all(
        from r in subquery(recent),
          join: a in Attempt,
          on: a.run_id == r.id and not a.old,
          distinct: a.run_id,
          order_by: [desc: a.position],
          select: %{
            repository: r.repository,
            number: r.number,
            title: r.title,
            run: r.id,
            attempt: a.id,
            step: a.step,
            state: a.state,
            finished_at: a.finished_at,
            summary: fragment("left(?->>'summary', 400)", a.handoff)
          }
      )

    Map.new(rows, fn row ->
      {{String.downcase(row.repository), row.number},
       %{
         row
         | summary: Koba.Work.Artifacts.clean(row.summary),
           number: Koba.Api.Answer.number(row.number)
       }}
    end)
  end

  defp row(t, asking, today, latest) do
    decision = decision?(Koba.Work.of(asking, t))
    high = t.priority in [1, 2]
    days = if t.due, do: Date.diff(t.due, today)
    soon = is_integer(days) and days <= 7

    failed =
      match?(%{state: s} when s in ["failed", "returned", "base", "changes_needed"], latest)

    stopped = match?(%{state: "stopped"}, latest)

    stuck =
      not stopped and (failed or attention?(t) or t.finding.waiting_for in [:issue, :external])

    next =
      cond do
        decision -> "Decision needed"
        stopped -> "Stopped at step #{latest.step}"
        failed -> "Step #{latest.step} #{String.replace(latest.state, "_", " ")}"
        true -> action(t.finding)
      end

    active = t.finding.state in @active and not (stuck or stopped or decision)

    groups = [
      {"all", true},
      {"focus", high or soon},
      {"high", high},
      {"due", soon},
      {"attention", stuck and not decision},
      {"decisions", decision},
      {"active", active}
    ]

    %{
      item: item(t),
      ticket: t,
      priority: @priority[t.priority] || "No priority",
      summary: latest && latest[:summary],
      next: next,
      failed: failed,
      stopped: stopped,
      # A decision, an answer, or a test that only the owner can do.
      for_owner: decision or owner_step?(asking, t) or Koba.Tickets.Finding.for_owner?(t.finding),
      group: nil,
      views: for({key, true} <- groups, do: key),
      due: due_label(days, t.due),
      overdue: days != nil and days < 0
    }
  end

  defp decision?(%{questions: questions}) do
    Enum.any?(questions, &(&1.reason in ["product_choice", "cost_or_public"]))
  end

  defp decision?(_), do: false

  defp owner_step?(asking, ticket) do
    case Koba.Work.of(asking, ticket) do
      %{questions: questions} -> Enum.any?(questions, &(&1.reason == "koba:owner"))
      _ -> false
    end
  end

  defp due_label(nil, _), do: nil
  defp due_label(n, date) when n < 0, do: "Overdue · #{date}"
  defp due_label(0, _), do: "Due today"
  defp due_label(1, _), do: "Due tomorrow"
  defp due_label(_, date), do: "Due #{date}"

  def drafts(reads, now) do
    rows =
      for read <- reads,
          %{"draft" => true} = pull <- read.pulls,
          !pull["merged_at"],
          do: draft(read, pull)

    all = draft_counts(rows, reads, now)
    groups = Enum.group_by(rows, & &1.repository)

    by_repository =
      Map.new(reads, fn read ->
        {read.repository, draft_counts(Map.get(groups, read.repository, []), [read], now)}
      end)

    Map.put(all, :by_repository, by_repository)
  end

  def draft_scope(drafts, repo) when repo in [nil, ""], do: Map.take(drafts, [:items, :counts])

  def draft_scope(drafts, repo) do
    case String.split(repo, ",", trim: true) do
      [_, _ | _] = names ->
        parts = for name <- names, part = drafts.by_repository[name], do: part
        times = for %{counts: %{read_at: %DateTime{} = time}} <- parts, do: time

        %{
          items:
            parts
            |> Enum.flat_map(& &1.items)
            |> Enum.sort_by(&{-&1.days, &1.repository, &1.number}),
          counts: %{
            total: parts |> Enum.map(& &1.counts.total) |> Enum.sum(),
            read_at: Enum.min(times, DateTime, fn -> nil end),
            days: Pulls.quiet_days(),
            unknown: parts |> Enum.map(& &1.counts.unknown) |> Enum.sum(),
            stale: Enum.any?(parts, & &1.counts.stale)
          }
        }

      _ ->
        Map.get_lazy(drafts.by_repository, repo, fn -> draft_counts([], [], nil) end)
    end
  end

  defp draft_counts(rows, reads, now) do
    items =
      rows
      |> Enum.filter(&(&1.days != nil and &1.days >= Pulls.quiet_days()))
      |> Enum.sort_by(&{-&1.days, &1.repository, &1.number})

    oldest = reads |> Enum.map(& &1.read_at) |> Enum.min(DateTime, fn -> nil end)

    counts = %{
      total: length(items),
      read_at: oldest,
      days: Pulls.quiet_days(),
      unknown: Enum.count(rows, &is_nil(&1.days)),
      stale: oldest != nil and DateTime.diff(now, oldest, :hour) >= 24
    }

    %{items: items, counts: counts}
  end

  defp draft(read, pull) do
    days =
      with text when is_binary(text) <- pull["updated_at"],
           {:ok, time, _} <- DateTime.from_iso8601(text),
           false <- DateTime.after?(time, read.read_at) do
        DateTime.diff(read.read_at, time, :day)
      else
        _ -> nil
      end

    %{
      repository: read.repository,
      number: pull["number"],
      url: pull["url"],
      title: pull["title"],
      days: days,
      read_at: read.read_at,
      assignee: pull["assignee"],
      next: draft_action(pull)
    }
  end

  defp draft_action(%{"conflict" => true}), do: "Review the conflict"

  defp draft_action(%{"checks" => checks}) when checks in ["ERROR", "FAILURE"],
    do: "Inspect the failed check"

  defp draft_action(%{"review" => "CHANGES_REQUESTED"}), do: "Check the requested changes"
  defp draft_action(_), do: "Check why the draft waits"
end
