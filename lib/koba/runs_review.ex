defmodule Koba.RunsReview do
  @moduledoc """
  Reviews the last runs of the tickets by itself, and corrects what fails again and again. It is a task of Koba
  that is on from the start. See `Koba.Tasks.Program`.

  A program first finds what repeats (`Koba.RunsReview.Groups`). Without a changed run, and without a new
  group, no model works. Then one session without tools says the cause of each group
  (`Koba.RunsReview.Judge`). One cause makes one ticket in the repository of the cause, also when the cause is
  in more than one step, and the ticket goes to the first place of the queue. The correction is a ticket as each other one, with the same steps and the same
  gate. A group whose correction did not help does not start a correction again.

  From time to time, the same run also looks at one full repository for what can go away
  (`Koba.RunsReview.Simplify`). A proposal gets its ticket in the same way, with the same limit for one day,
  but the ticket goes to the backlog and not to the queue: the owner decides when it starts.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Planner, Repo, Tasks, Work, Workspace}
  alias Koba.Planner.{Item, Plan, Source, Tracker}
  alias Koba.RunsReview.{CheckLine, Group, Groups, Judge, Simplify, Usage}
  alias Koba.Tasks.Program
  alias Koba.Work.{Attempt, Queue, Run}

  @id "review-runs"
  # The days of attempts that one look compares.
  @days 14
  @model "claude-opus-5-6"
  # Only the owner can act on these causes.
  @owner ["computer", "owner decision", "not known"]

  @steps [
    {"read", "Read the runs that changed"},
    {"group", "Find what repeats"},
    {"judge", "Find the causes"},
    {"simplify", "Look for what can go away"},
    {"tickets", "Make the tickets"},
    {"measure", "Measure the corrections"}
  ]

  def id, do: @id

  def tasks do
    [
      %{
        "id" => @id,
        "name" => "Review the runs",
        "about" =>
          "Examines the runs of the tickets that changed, finds what fails again and again, and makes a " <>
            "ticket for each cause. It uses no model when no run changed.",
        "kind" => "runs",
        "minutes" => 60,
        "schedule" => nil,
        "steps" => @steps,
        "source" => "lib/koba/runs_review.ex",
        "page" => "/runs-review"
      }
    ]
  end

  ## Settings

  def minutes, do: Tasks.option(@id, "minutes", 60)
  def limit, do: Tasks.option(@id, "tickets_a_day", 3)

  def set_minutes(minutes) when minutes in [30, 60], do: Tasks.put_option(@id, "minutes", minutes)
  def set_minutes(_), do: {:error, "Select 30 or 60 minutes"}

  def set_limit(limit) when limit in 0..20, do: Tasks.put_option(@id, "tickets_a_day", limit)
  def set_limit(_), do: {:error, "The limit is a number from 0 to 20"}

  @doc """
  The percentage of the weekly limit of the subscription above which the review uses no model. Claude Code
  gives only the percentage of the limits of one week, and no number for one day, so this limit is weekly.
  """
  def weekly, do: Tasks.option(@id, "weekly_percent", 90)

  def set_weekly(percent) when percent in 1..100,
    do: Tasks.put_option(@id, "weekly_percent", percent)

  def set_weekly(_), do: {:error, "The weekly limit is a percentage from 1 to 100"}

  @doc "The highest percentage of the weekly limits in a report of the use, or nil when the report has none."
  def weekly_now(usage) do
    for(
      %{"name" => "" <> name, "percent" => percent} <- usage["limits"] || [],
      is_number(percent) and name =~ "week",
      do: percent
    )
    |> Enum.max(fn -> nil end)
  end

  @doc "Why the review uses no model now, or nil when the weekly limit of the subscription permits it."
  def stop_text(usage) do
    now = weekly_now(usage)

    if now != nil and now > weekly(),
      do:
        "The weekly limit of the subscription is at #{now} percent, and the review stops above " <>
          "#{weekly()} percent. Koba used no model"
  end

  ## The run

  def run(run, _task) do
    now = DateTime.utc_now(:second)
    since = looked_at()
    usage = Usage.read()
    refresh_drafts()
    Program.keep(run, %{"usage" => usage, "since" => since && DateTime.to_iso8601(since)})

    case Program.step(run, "read", fn _ -> read(since, now) end) do
      {:ok, _text, found} ->
        look(run, found, usage["payment"], stop_text(usage))
        Tasks.put_option(@id, "looked_at", DateTime.to_iso8601(now))

      {:skip, text} ->
        Program.skip(run, ~w(group judge simplify tickets measure), text)
        Tasks.put_option(@id, "looked_at", DateTime.to_iso8601(now))

      {:error, text} ->
        {:error, text}
    end
  end

  # `stop` is the text of `stop_text/1`. With it, the two steps that use a model do not work.
  defp look(run, %{rows: rows} = found, payment, stop) do
    {:ok, _, groups} = Program.step(run, "group", fn _ -> group(found, payment) end)
    Program.step(run, "judge", fn _ -> judge(groups, payment, stop) end)
    Program.step(run, "simplify", fn _ -> if stop, do: {:skip, stop}, else: Simplify.look() end)
    Program.step(run, "tickets", fn _ -> tickets() end)
    Program.step(run, "measure", fn _ -> measure(rows) end)
    :ok
  end

  @doc """
  If a look must start before its time: a run of a ticket did not start, and it got to 15 minutes without a
  change after the last look and after the end of the last run of this task. This check uses no model.
  `Koba.Tasks.interval_due?/2` asks it.
  """
  def early?(now, last_end) do
    since = Enum.max([last_end | List.wrap(looked_at())], DateTime)

    Enum.any?(open_runs(), fn run ->
      at = Work.not_started_since(run, now)
      at != nil and DateTime.compare(DateTime.add(at, Work.quiet()), since) == :gt
    end)
  end

  defp looked_at do
    with "" <> text <- Tasks.option(@id, "looked_at"),
         {:ok, time, _} <- DateTime.from_iso8601(text) do
      time
    else
      _ -> nil
    end
  end

  @doc """
  The attempts of the last days and the runs that do not start, or `{:skip, text}` when no run changed since
  `since` and each open run started. Finished runs count too, so the rows are all attempts of the last days.
  """
  def read(since, now) do
    from = DateTime.add(now, -@days, :day)

    changed =
      since == nil or
        Repo.exists?(from a in Attempt, where: a.started_at > ^since or a.finished_at > ^since)

    # A run that does not start changes nothing, so the attempts do not show it.
    waiting = Groups.waiting(open_runs(), now, own())

    if changed or waiting != [] do
      rows =
        Repo.all(
          from a in Attempt,
            join: r in Run,
            on: r.id == a.run_id,
            where: a.started_at > ^from and not is_nil(a.finished_at),
            order_by: [a.run_id, a.position],
            select: %{
              run: a.run_id,
              repository: r.repository,
              number: r.number,
              position: a.position,
              step: a.step,
              kind: a.kind,
              state: a.state,
              message: a.message,
              cost: a.cost,
              worked: a.worked,
              tokens_in: a.tokens_in,
              tokens_out: a.tokens_out,
              started_at: a.started_at,
              at: a.finished_at
            }
        )
        |> Enum.map(fn row ->
          seconds = if row.worked > 0, do: row.worked, else: DateTime.diff(row.at, row.started_at)

          Map.merge(row, %{
            seconds: max(seconds, 0),
            cost: row.cost || 0.0,
            tokens: (row.tokens_in || 0) + (row.tokens_out || 0)
          })
        end)

      stuck = waiting |> Enum.map(& &1.count) |> Enum.sum()

      {:ok,
       "#{length(rows)} attempts of the last #{@days} days. #{stuck} runs do not start and did not change " <>
         "for 15 minutes", %{rows: rows, waiting: waiting}}
    else
      {:skip, "No run changed. Koba used no model"}
    end
  end

  defp open_runs do
    Repo.all(
      from r in Run,
        where: is_nil(r.finished_at) and r.state == "starting",
        select:
          map(r, [
            :repository,
            :number,
            :step,
            :state,
            :message,
            :changed_at,
            :queued_at,
            :held,
            :pause
          ])
    )
  end

  defp group(%{rows: rows, waiting: waiting}, payment) do
    found = Groups.find(rows, own()) ++ waiting
    now = DateTime.utc_now(:second)

    groups =
      for group <- found do
        data = %{
          "tickets" => group.tickets,
          "seconds" => group.seconds,
          "cost" => group.cost,
          "tokens" => group.tokens,
          "texts" => group.texts,
          "payment" => payment
        }

        (Repo.get(Group, group.key) ||
           %Group{
             key: group.key,
             kind: group.kind,
             repository: group.repository,
             step: group.step
           })
        |> Ecto.Changeset.change(
          title: group.title,
          count: group.count,
          data: data,
          first_at: group.first_at,
          last_at: group.last_at,
          updated_at: now
        )
        |> Repo.insert_or_update!()
      end

    {:ok, "#{length(groups)} groups repeat", groups}
  end

  @doc "The tickets that this review made. Their runs make no group, so the review has no loop."
  def own do
    Repo.all(
      from i in Item,
        join: p in Plan,
        on: p.id == i.plan_id,
        where: like(p.source, "runs:%") and not is_nil(i.number),
        select: {fragment("lower(?)", p.repository), i.number}
    )
  end

  @doc """
  Says the cause of each new group with one session of a model. A group gets a new judgement only when it is
  much more frequent. With `stop`, the text of `stop_text/1`, no model works. A group that has the cause of
  another group gets the cause key of that group, so the two groups share one ticket.
  """
  def judge(groups, payment, stop \\ nil) do
    new =
      Enum.filter(groups, fn group ->
        group.state in ["found", "limit"] and
          (group.cause == nil or group.count >= 2 * (group.judged_count || group.count))
      end)

    cond do
      new == [] ->
        {:skip, "No new group. Koba used no model"}

      stop ->
        {:skip, stop}

      true ->
        known = known(new)

        with {:ok, answers, cost} <- Judge.ask(Tasks.option(@id, "model", @model), new, known) do
          for group <- new, answer = answers[group.key] do
            change(group,
              cause: answer["cause"],
              proof: String.slice(answer["proof"] || "", 0, 1_000),
              sure: answer["sure"],
              judged_count: group.count,
              # Only the word `true` of the judge holds a run. See `Koba.RunsReview.Hold`.
              hold: answer["holds_runs"] == true,
              cause_key: cause_key(group, answers, new ++ known)
            )
          end

          {:ok,
           "#{map_size(answers)} of #{length(new)} groups have a cause. " <>
             "Use: #{Usage.cost_text([{payment, cost, nil}])}"}
        end
    end
  end

  # The groups that have a cause already. The judge says when a new group has the cause of one of them.
  defp known(new) do
    keys = Enum.map(new, & &1.key)

    Repo.all(
      from g in Group,
        where:
          not is_nil(g.cause) and g.kind != "simplification" and g.key not in ^keys and
            g.state in ["found", "limit", "ticket", "helped", "came_back"],
        order_by: [desc: g.last_at],
        limit: 40
    )
  end

  # The cause key of a group is the key of the first group of its cause. A cause is in one repository, so a
  # group with another repository of the cause keeps its own ticket.
  defp cause_key(group, answers, all) do
    same =
      for {key, %{"same_as" => "" <> other}} <- answers, other != key, into: %{}, do: {key, other}

    by_key = Map.new(all, &{&1.key, &1})
    cause = fn one -> (answers[one.key] || %{})["cause"] || one.cause end

    with first when first != group.key <- first(group.key, same, []),
         %Group{} = other <- by_key[first],
         true <-
           target(%{group | cause: cause.(group)}) == target(%{other | cause: cause.(other)}) do
      other.cause_key || other.key
    else
      # The group is the first of its cause, or the answer names no group that Koba knows.
      _ -> group.cause_key
    end
  end

  # Follows `same_as` to its end. When the answers make a circle, the smallest key of the circle is the first.
  defp first(key, same, seen) do
    case same[key] do
      nil ->
        key

      other ->
        if other in [key | seen],
          do: Enum.min([other | Enum.take_while([key | seen], &(&1 != other))]),
          else: first(other, same, [key | seen])
    end
  end

  @doc """
  Makes the tickets of the groups that have a cause, and of the proposals of the look at a full repository,
  until the limit of new tickets for one day. The group with the most work is first. The groups with one
  cause make one ticket. A group whose cause has a ticket already makes no second one.
  """
  def tickets do
    groups =
      Repo.all(
        from g in Group,
          where:
            g.state in ["found", "limit"] and (not is_nil(g.cause) or g.kind == "simplification"),
          order_by: [desc: fragment("(?->>'seconds')::bigint", g.data)]
      )

    {made, _joined} =
      Enum.reduce(groups, {0, []}, fn group, {made, joined} ->
        cond do
          group.key in joined ->
            {made, joined}

          group.cause in @owner ->
            change(group,
              state: "owner",
              note: "Koba makes no ticket for this cause. Only you can decide it."
            )

            {made, joined}

          join(group) ->
            {made, joined}

          made_today() >= limit() ->
            change(group,
              state: "limit",
              note:
                "The limit of new tickets for one day is #{limit()}. Koba tries again tomorrow."
            )

            {made, joined}

          true ->
            others =
              Enum.filter(groups, fn other ->
                other.key != group.key and other.kind != "simplification" and
                  other.cause not in @owner and plan_key(other) == plan_key(group)
              end)

            case ticket(group, others) do
              {:ok, text} ->
                text = text <> hold_text(group, others)

                change(group,
                  state: "ticket",
                  note: text,
                  ticket_count: group.count,
                  ticketed_at: DateTime.utc_now(:second)
                )

                # Only the first group counts for the limit of one day, because the cause has one ticket.
                for other <- others do
                  change(other,
                    state: "ticket",
                    ticket_count: other.count,
                    note: "The cause is the same as for step #{group.step}. #{text}"
                  )
                end

                {made + 1, Enum.map(others, & &1.key) ++ joined}

              {:error, text} ->
                change(group, note: "Koba could not make the ticket: #{text}")
                {made, joined}
            end
        end
      end)

    {:ok, if(made == 1, do: "1 new ticket", else: "#{made} new tickets")}
  end

  # What the page says when the cause holds the active runs. See `Koba.RunsReview.Hold`.
  defp hold_text(group, others) do
    case for(%{hold: true, repository: name} <- [group | others], uniq: true, do: name) do
      [] ->
        ""

      names ->
        " This cause makes the active runs wrong. Koba holds the runs of #{Enum.join(names, ", ")} " <>
          "between two steps, and it continues them when the correction is done."
    end
  end

  @doc "The key of the plan that has the ticket of a group. The groups with one cause have one key."
  def plan_key(group), do: "runs:" <> (group.cause_key || group.key)

  # When another group made the ticket of this cause: this group gets that ticket, and Koba makes no second
  # one. A cause that comes back after its correction gets a link to the ticket, and no new correction.
  defp join(%{kind: "simplification"}), do: nil

  defp join(group) do
    cause = group.cause_key || group.key

    made? =
      Repo.exists?(
        from g in Group,
          where:
            (g.cause_key == ^cause or g.key == ^cause) and g.key != ^group.key and
              g.state in ["ticket", "helped", "came_back"]
      )

    with true <- made?,
         %{} = plan <- Source.plan(plan_key(group)),
         %{number: "" <> number} <- Source.item(plan) do
      done = corrected_at(group)

      if done && DateTime.compare(group.last_at, done) == :gt do
        change(group,
          state: "came_back",
          measured_at: DateTime.utc_now(:second),
          note:
            "This cause came back after the correction of ticket #{number}. Koba makes no second " <>
              "ticket, and it does not start the correction again."
        )
      else
        change(group,
          state: "ticket",
          ticket_count: group.count,
          note:
            "Ticket #{number} corrects the same cause, so Koba made no second ticket. " <>
              wrote(Tracker.comment(plan.repository, number, comment(group, plan.repository)))
        )
      end
    else
      _ -> nil
    end
  end

  defp wrote(:ok), do: "Koba wrote this step to the ticket."
  defp wrote(_error), do: "Koba could not write this step to the ticket."

  defp comment(group, target),
    do: "The review of the runs found the same cause in one more step. #{also(group, target)}"

  def made_today do
    start = DateTime.new!(Date.utc_today(), ~T[00:00:00], "Etc/UTC")
    Repo.aggregate(from(g in Group, where: g.ticketed_at >= ^start), :count)
  end

  # One cause has one ticket: the key of the cause is the key of the plan.
  defp ticket(group, others) do
    target = target(group)

    with {:ok, plan, _} <- Source.draft(source(group, target, others)),
         %{} = item <- Source.item(plan) || {:error, "The draft of this group is gone"},
         {:ok, item} <- create(plan, item, status(group)) do
      if group.kind == "simplification",
        do:
          {:ok,
           "Ticket #{item.number} proposes it. It is in the backlog, and you decide when it starts."},
        else: first_in_queue(plan.repository, item)
    end
  end

  # A proposal corrects no failure, so its ticket does not go before the other work.
  defp status(%{kind: "simplification"}), do: "backlog"
  defp status(_group), do: "todo"

  # A defect of Koba goes to the repository of Koba, when the workspace has it.
  defp target(%{cause: "koba"} = group) do
    names = for entry <- Workspace.config()["repositories"], do: entry["repository"]
    Enum.find(names, group.repository, &(String.downcase(&1) |> String.ends_with?("/koba")))
  end

  defp target(group), do: group.repository

  @doc """
  The use of the sessions of a group as a text. `Koba.RunsReview.Usage.cost_text/1` decides it, as on each
  page: only an API key pays real dollars, and a subscription has tokens.
  """
  def use_text(data, payment),
    do: "the sessions used " <> Usage.cost_text([{payment, data["cost"], data["tokens"]}])

  @use ~r/( seconds of work, )[^\n]*?(, in the last \d+ days\.)/

  @doc """
  Writes the use of the sessions again in each draft of the review that is not a ticket yet. A draft keeps
  its text from the look that made it, so it can have the price of the API as money from a time when Koba
  did not know that a subscription pays (#168). Only the part with the use changes.
  """
  def refresh_drafts do
    groups = Repo.all(from g in Group, where: g.kind != "simplification")
    plans = Source.plans(groups |> Enum.map(&plan_key/1) |> Enum.uniq())

    for {key, list} <- Enum.group_by(groups, &plan_key/1),
        plan = plans[key],
        %{state: "draft", number: nil} = item <- [plan && Source.item(plan)] do
      spec =
        Enum.reduce(list, item.spec, fn group, spec ->
          start =
            if "runs:" <> group.key == key,
              do: "Before the correction: ",
              else: "Also step #{group.step}: "

          use = use_text(group.data, group.data["payment"])

          String.replace(spec, ~r/#{Regex.escape(start)}[^\n]*?in the last \d+ days\./, fn line ->
            Regex.replace(@use, line, fn _, before, later -> before <> use <> later end)
          end)
        end)

      if spec != item.spec, do: item |> Ecto.Changeset.change(spec: spec) |> Repo.update!()
    end

    :ok
  end

  @doc "The source of a group for `Koba.Planner.Source`. A private repository gives no name and no text to another one."
  def source(group, target, others \\ [])

  def source(%{kind: "simplification"} = group, target, _others) do
    data = group.data

    %{
      key: plan_key(group),
      kind: "look at the full repository",
      repository: target,
      title: group.title,
      text:
        "A look at the full repository proposes this simplification. #{List.first(data["texts"] || [])} " <>
          "Why the behavior stays the same: #{group.proof} Do not remove or weaken a check of " <>
          "permissions, of secrets, or of a loss of data.",
      time: group.last_at,
      evidence: "Files: #{Enum.join(data["files"] || [], ", ")}",
      path: "/runs-review"
    }
  end

  def source(group, target, others) do
    open? = open?(group, target)
    data = group.data

    measurement =
      "Before the correction: #{group.count} times in #{length(data["tickets"] || [])} tickets, " <>
        "#{data["seconds"]} seconds of work, #{use_text(data, data["payment"])}, in the last #{@days} days."

    # The other steps that have the same cause. They are first, so that a long proof does not remove them.
    also = Enum.map(others, &also(&1, target))

    steps =
      if others != [],
        do: " The cause is in the steps #{Enum.map_join([group | others], ", ", & &1.step)}."

    %{
      key: plan_key(group),
      kind: "review of the runs",
      repository: target,
      title: if(open?, do: group.title, else: "Step #{group.step} of the runs repeats a problem"),
      text:
        "Cause: #{group.cause} (#{group.sure}).#{steps} #{if open?, do: group.proof} #{measurement}",
      time: group.last_at,
      evidence:
        if(open?,
          do:
            Enum.join(
              also ++ ["Tickets: #{Enum.join(data["tickets"] || [], ", ")}" | data["texts"] || []],
              "\n\n"
            ),
          else: Enum.join([measurement | also], "\n\n")
        ),
      path: "/runs-review"
    }
  end

  # A private repository gives no name and no text to a public one.
  defp open?(group, target),
    do:
      String.downcase(target) == String.downcase(group.repository) or
        not Workspace.public?(target)

  defp also(group, target) do
    data = group.data

    "Also step #{group.step}: #{group.count} times in #{length(data["tickets"] || [])} tickets, " <>
      "#{data["seconds"]} seconds of work, #{use_text(data, data["payment"])}, in the last #{@days} days." <>
      if(open?(group, target), do: " #{group.title}", else: "")
  end

  defp create(_plan, %{state: state} = item, _status) when state in ["backlog", "todo"],
    do: {:ok, item}

  defp create(plan, %{state: "draft"} = item, status) do
    case Source.target(plan) do
      nil ->
        {:error, "The repository has no tracker in koba.json"}

      target ->
        with :ok <- Planner.create(item, target, status), do: {:ok, Planner.item(item.id)}
    end
  end

  defp create(_plan, item, _status),
    do: {:error, item.error || "Koba does not know if the tracker has the ticket"}

  defp first_in_queue(repository, item) do
    ticket = %{repository: repository, number: item.number, title: item.title, aliases: []}

    line =
      Work.of(Queue.waiting(), ticket) ||
        case Queue.add(ticket, %{"due" => "today"}) do
          {:ok, line} -> line
          _ -> Work.of(Queue.waiting(), ticket)
        end

    if line do
      Queue.move(line.id, :next)

      # The runs that wait for this correction are at their step boundary at the next look of the queue.
      {:ok, "Ticket #{item.number} is in the first place of the queue."}
    else
      {:ok, "Ticket #{item.number} exists. An agent works on it, or it had a run."}
    end
  end

  # After the run of the correction is done, the same group must stay away.
  defp measure(rows) do
    # A proposal has no failure that can come back.
    groups = Repo.all(from g in Group, where: g.state == "ticket" and g.kind != "simplification")

    results =
      for group <- groups, done = corrected_at(group) do
        later = Enum.count(rows, &(same?(&1, group) and DateTime.compare(&1.at, done) == :gt))

        cond do
          DateTime.compare(group.last_at, done) == :gt ->
            change(group,
              state: "came_back",
              measured_at: DateTime.utc_now(:second),
              note:
                "The correction did not help: the group came back after it. Koba does not start it again."
            )

          later >= 5 ->
            change(group,
              state: "helped",
              measured_at: DateTime.utc_now(:second),
              note:
                "The correction helped: step #{group.step} ran #{later} times after it without this group."
            )

          true ->
            nil
        end
      end

    {:ok, "#{Enum.count(results, & &1)} of #{length(groups)} corrections have a result"}
  end

  defp same?(row, group),
    do:
      row.step == group.step and
        String.downcase(row.repository) == String.downcase(group.repository)

  @doc "When the run of the ticket of a group was done, or nil while the correction is open."
  def corrected_at(group) do
    with %{} = plan <- Source.plan(plan_key(group)),
         %{number: "" <> number} <- Source.item(plan),
         %{finished_at: %DateTime{} = time} <-
           Enum.find(Work.runs(plan.repository, number), &(&1.state == "done")) do
      time
    else
      _ -> nil
    end
  end

  defp change(group, changes), do: group |> Ecto.Changeset.change(changes) |> Repo.update!()

  ## What the page and the API show

  @doc "The groups with their tickets, the newest first, and the settings."
  def view do
    groups = Repo.all(from g in Group, order_by: [desc: g.last_at], limit: 200)
    plans = Source.plans(Enum.map(groups, &plan_key/1))
    last = Program.last_result(@id)
    usage = (last && last.result["usage"]) || %{}

    %{
      groups:
        for group <- groups do
          plan = plans[plan_key(group)]
          item = plan && Source.item(plan)

          %{
            group: group,
            ticket:
              item &&
                %{
                  number: item.number,
                  url: item.url,
                  state: item.state,
                  repository: plan.repository
                },
            plan_path: plan && Source.path(plan)
          }
        end,
      usage: usage,
      weekly: weekly(),
      weekly_now: weekly_now(usage),
      stop: stop_text(usage),
      check: CheckLine.read(),
      looked_at: looked_at(),
      minutes: minutes(),
      limit: limit(),
      made_today: made_today()
    }
  end

  def state_text("found"), do: "Found"
  def state_text("ticket"), do: "A ticket corrects it"
  def state_text("owner"), do: "Waits for you"
  def state_text("limit"), do: "Waits for tomorrow"
  def state_text("helped"), do: "Corrected"
  def state_text("came_back"), do: "Came back"
  def state_text(other), do: other
end
