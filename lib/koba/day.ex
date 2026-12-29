defmodule Koba.Day do
  @moduledoc """
  The page of the day for the owner: what shipped, the demo of each visible change, what was not proven, and
  at most three decisions with a recommendation. See issue 82.

  A comment about a finished ticket becomes a new ticket with one button, and the finished ticket stays
  finished. The message of the day has the same content in short form. It stays a dry run until the owner
  confirms the destination on the page.
  """
  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Koba.{Observer, Planner, Repo, Work, Workspace}
  alias Koba.Planner.Tracker
  alias Koba.Projects.{Drafts, Option}
  alias Koba.Tasks.{Publisher, Schedule}
  alias Koba.Work.{Artifacts, Attempt, Run}

  @decisions 3
  @hours 24
  @option "day.message"
  # The hour of the computer after which the message goes out.
  @send_at 18
  @demo ~w(screenshot demo)

  schema "day_tickets" do
    field :key, :string
    field :repository, :string
    field :number, :string
    field :comment, :string
    field :plan_id, :integer
    field :created_at, :utc_datetime
  end

  @doc """
  `shipped` has each run that came to the last step in the last 24 hours, with its demos. `not_proven` has
  the ones of them with a criterion that is open, or without a check. `decisions` has at most three, the most
  important first, and `more` says how many more wait.
  """
  def report(now \\ DateTime.utc_now(:second)) do
    shipped = shipped(DateTime.add(now, -@hours, :hour))
    waiting = decisions(Work.asking())

    %{
      at: now,
      shipped: shipped,
      demos: for(run <- shipped, demo <- run.demos, do: Map.put(demo, :run, run)),
      not_proven: Enum.filter(shipped, &(&1.open != [] or &1.unchecked)),
      decisions: Enum.take(waiting, @decisions),
      more: max(length(waiting) - @decisions, 0)
    }
  end

  defp shipped(since) do
    runs =
      Repo.all(
        from r in Run,
          where:
            r.step == 20 and r.state not in ~w(starting working asks failed stopped) and
              fragment("coalesce(?, ?)", r.finished_at, r.changed_at) >= ^since,
          order_by: [desc: fragment("coalesce(?, ?)", r.finished_at, r.changed_at)]
      )

    ids = Enum.map(runs, & &1.id)

    attempts =
      Repo.all(
        from a in Attempt,
          where: a.run_id in ^ids and not a.old,
          order_by: a.position,
          select: %{
            id: a.id,
            run_id: a.run_id,
            handoff: a.handoff,
            proof: fragment("? - 'output'::text", a.proof)
          }
      )
      |> Enum.group_by(& &1.run_id)

    made = made(runs)

    runs
    # A second run of the same ticket in one day is one line.
    |> Enum.uniq_by(&{String.downcase(&1.repository), &1.number})
    |> Enum.map(fn run ->
      own = attempts[run.id] || []

      summary =
        own
        |> Enum.reverse()
        |> Enum.find_value(
          &(is_map(&1.handoff) && is_binary(&1.handoff["summary"]) && &1.handoff["summary"])
        )

      %{
        id: run.id,
        repository: run.repository,
        number: run.number,
        title: run.title,
        at: run.finished_at || run.changed_at,
        summary: summary && Artifacts.clean(summary),
        # nil is a run from before Koba kept the criteria: the proof is not known.
        open: run.left_open || [%{"text" => "Koba has no list of the criteria of this run."}],
        unchecked: run.unchecked,
        demos: demos(run, own),
        made: Map.get(made, {String.downcase(run.repository), run.number}, [])
      }
    end)
  end

  defp demos(run, attempts) do
    for attempt <- attempts,
        item <- Artifacts.items(run.repository, attempt),
        item.kind in @demo do
      media = item[:media]

      %{
        kind: item.kind,
        label: item.label,
        href: item.href,
        media:
          media &&
            "/tickets/#{run.repository}/#{run.number}/evidence/#{run.id}/#{attempt.id}/#{media}"
      }
    end
    |> Enum.uniq_by(&{&1.label, &1.href})
  end

  # The most important first: the priority of the ticket, then the time of the question.
  defp decisions(asking) do
    priorities = priorities(for {_, %{run: run}} <- asking, uniq: true, do: run.repository)

    for {_, %{run: run, questions: questions, texts: texts}} <- asking,
        {text, question} <- pairs(questions, texts) do
      recommended = question && question.parts["recommended"]

      %{
        run: run,
        question: question,
        text: text,
        recommended: recommended && recommended["answer"],
        why: recommended && (recommended["why"] || recommended["reason"]),
        priority: priorities[{String.downcase(run.repository), to_string(run.number)}],
        asked_at: (question && question.asked_at) || run.changed_at || run.started_at
      }
    end
    |> Enum.sort_by(&{&1.priority || 5, DateTime.to_unix(&1.asked_at || DateTime.utc_now())})
  end

  # A question of the terminal has only its text.
  defp pairs([], texts), do: Enum.map(texts, &{&1, nil})
  defp pairs(questions, texts), do: Enum.zip(texts, questions)

  defp priorities(repositories) do
    for repository <- repositories,
        ticket <- Observer.report(repository).tickets,
        into: %{},
        do: {{String.downcase(repository), to_string(ticket.number)}, ticket.priority}
  end

  ## A comment becomes a ticket

  defp made(runs) do
    names = runs |> Enum.map(&String.downcase(&1.repository)) |> Enum.uniq()

    rows =
      Repo.all(
        from d in __MODULE__,
          where: fragment("lower(?)", d.repository) in ^names,
          order_by: d.id
      )

    plans = Planner.plans(names, 200) |> Map.new(&{&1.id, &1})

    rows
    |> Enum.map(
      &Map.put(
        Map.take(&1, [:id, :comment, :repository, :number]),
        :item,
        item(plans[&1.plan_id])
      )
    )
    |> Enum.group_by(&{String.downcase(&1.repository), &1.number})
  end

  defp item(%{items: [item | _]}), do: Map.take(item, [:state, :number, :url, :error, :title])
  defp item(_plan), do: nil

  @doc """
  Makes a new ticket from a comment about a finished ticket, with a link to it. The same comment for the
  same ticket makes one ticket, also when the button is pressed two times. Gives `{:ok, item}` with the
  ticket, or `{:error, reason}`. After an error, the draft stays in the planner.
  """
  def ticket(repository, number, comment) do
    comment = String.trim(comment || "")
    number = to_string(number)

    cond do
      comment == "" -> {:error, "Write the comment first"}
      String.length(comment) > 4_000 -> {:error, "The comment can have 4,000 characters at most"}
      true -> once(repository, number, comment)
    end
  end

  defp once(repository, number, comment) do
    key =
      :sha256
      |> :crypto.hash([String.downcase(repository), 0, number, 0, comment])
      |> Base.encode16(case: :lower)

    row = %__MODULE__{
      key: key,
      repository: repository,
      number: number,
      comment: comment,
      created_at: DateTime.utc_now(:second)
    }

    case Repo.insert(row, on_conflict: :nothing, conflict_target: :key) do
      {:ok, %{id: id} = row} when id != nil ->
        plan =
          Drafts.add(
            repository,
            "A comment about the finished ticket #{reference(number)}.",
            title(comment),
            spec(number, comment)
          )

        row |> Ecto.Changeset.change(plan_id: plan.id) |> Repo.update!()
        create(plan.id, repository)

      _ ->
        case Repo.get_by(__MODULE__, key: key) do
          # The draft is there. The planner does not make a second ticket from it.
          %{plan_id: plan_id} when plan_id != nil -> create(plan_id, repository)
          _ -> {:error, "Koba makes this ticket now"}
        end
    end
  end

  # `Planner.create/3` lets only one caller write, and only from a draft.
  defp create(plan_id, repository) do
    [item | _] = Repo.all(from i in Planner.Item, where: i.plan_id == ^plan_id, order_by: i.id)
    [{target, _name} | _] = Tracker.targets(repository)

    case item.state do
      "draft" ->
        with :ok <- Planner.create(item, target, "backlog"), do: {:ok, Planner.item(item.id)}

      "writes" ->
        {:error, "Koba makes this ticket now"}

      "unsure" ->
        {:error, item.error || "Koba does not know if the ticket is there. Look in the tracker."}

      _ ->
        {:ok, item}
    end
  end

  defp title(comment),
    do: comment |> String.split("\n") |> hd() |> String.slice(0, 80)

  defp spec(number, comment) do
    """
    ## Goal

    #{comment}

    ## Refs

    This follows the finished ticket #{reference(number)}. That ticket stays finished.
    """
  end

  defp reference(number), do: if(number =~ ~r/\A\d+\z/, do: "#" <> number, else: number)

  ## The message

  @doc "The text of the message of the day, in short form."
  def message(report) do
    shipped =
      for run <- report.shipped,
          do: "- #{short(run.repository)} #{reference(to_string(run.number))} #{run.title}"

    not_proven =
      for run <- report.not_proven,
          do: "- #{short(run.repository)} #{reference(to_string(run.number))}"

    decisions =
      for decision <- report.decisions do
        recommended =
          if decision.recommended, do: " Recommended: #{decision.recommended}.", else: ""

        "- #{short(decision.run.repository)} #{reference(to_string(decision.run.number))}: " <>
          String.slice(decision.text || "", 0, 160) <> recommended
      end

    more = if report.more > 0, do: ["#{report.more} more wait."], else: []

    [
      "**Koba, #{Date.to_iso8601(DateTime.to_date(report.at))}**",
      part("Shipped", shipped, "Nothing shipped."),
      part("Not proven", not_proven, nil),
      part("Decisions", decisions ++ more, "No decision waits.")
    ]
    |> Enum.filter(& &1)
    |> Enum.join("\n")
    |> String.slice(0, 1_900)
  end

  defp part(_name, [], nil), do: nil
  defp part(name, [], empty), do: "#{name}: #{empty}"
  defp part(name, lines, _empty), do: Enum.join(["#{name}:" | lines], "\n")

  defp short(repository), do: repository |> String.split("/") |> List.last()

  @doc """
  The destination of the message: `on?` after the owner confirmed it, the `thread`, the places that
  `koba.json` has, the day of the last message, and the last error.
  """
  def destination do
    config = Workspace.config()
    saved = Option.get(@option)
    threads = get_in(config, ["discord", "threads"]) || %{}
    feed = get_in(config, ["discord", "feed"])

    places =
      if(feed, do: [{"The feed", feed}], else: []) ++
        for {name, id} <- Enum.sort(threads), do: {name, id}

    %{
      on?: saved["on"] == true and Enum.any?(places, &(elem(&1, 1) == saved["thread"])),
      thread: saved["thread"],
      places: places,
      sent: saved["sent"],
      error: saved["error"],
      problem: Publisher.problem(config)
    }
  end

  @doc "The owner confirms a thread of `koba.json` and the automatic message. Only the page calls this."
  def confirm(thread) do
    if Enum.any?(destination().places, &(elem(&1, 1) == thread)) do
      Option.put(@option, %{"on" => true, "thread" => thread})
    else
      {:error, "koba.json does not have this thread"}
    end
  end

  def stop, do: Option.put(@option, Map.put(Option.get(@option), "on", false))

  @doc """
  Sends the message of this day one time, after the hour of the message. Without a confirmed destination,
  no message leaves Koba. The key of the day lets Oshaberi send it one time.
  """
  def send_due(now \\ DateTime.utc_now(:second)) do
    local = Schedule.to_local(now)
    day = Date.to_iso8601(NaiveDateTime.to_date(local))
    destination = destination()

    if destination.on? and destination.sent != day and local.hour >= @send_at do
      saved = Option.get(@option)

      case Publisher.deliver(
             Workspace.config(),
             destination.thread,
             message(report(now)),
             "koba-day-#{day}"
           ) do
        {:ok, _link} -> Option.put(@option, saved |> Map.put("sent", day) |> Map.delete("error"))
        {:error, _kind, text} -> Option.put(@option, Map.put(saved, "error", text))
        _ -> :ok
      end
    else
      :ok
    end
  end
end
