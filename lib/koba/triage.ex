defmodule Koba.Triage do
  @moduledoc """
  Looks for new problems in all repositories of `koba.json`, collects what is known, and proposes a triage. It is
  a task of the page Tasks, and its events are on the page Triage. See issue 12.

  A run reads the sources (`Koba.Triage.Sources`), keeps each problem as one event, and gives at most 5 events to
  a model, the worst first. An event gets a second triage only when it is much more frequent, or when it comes
  back after its ticket closed. The triage is a draft: the owner makes the ticket with one click, or a rule of
  the repository lets Koba make it. Nothing here starts a correction, and Koba changes no live system.

  A dry run reads the sources and says what it would do. It starts no session, and it writes no event, no draft,
  and no comment.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Board, Config, Planner, Repo, Tasks, TrackerWrites, Workspace}
  alias Koba.Planner.Source
  alias Koba.Tasks.{Lanes, Program, Trace}
  alias Koba.Triage.{Collector, Event, GitHub, Judge, Sources}

  @id "triage"
  @topic "triage"
  @sessions 5
  # An event with this many times the count of its last triage gets a new one.
  @much_more 3

  @steps [
    {"sources", "Read the sources"},
    {"events", "Find the new problems"},
    {"triage", "Collect and triage"},
    {"drafts", "Make the drafts"}
  ]

  def tasks do
    [
      %{
        "id" => @id,
        "name" => "Triage the problems",
        "about" =>
          "Reads the failed runs of GitHub Actions, the open errors of Sentry, the failed checks of Koba, " <>
            "and the new issues of all repositories. A model triages at most #{@sessions} new problems. The page Triage has the results.",
        "kind" => "triage",
        "minutes" => 120,
        "steps" => @steps,
        "source" => "lib/koba/triage.ex",
        "page" => "/triage"
      }
    ]
  end

  def id, do: @id
  def sessions, do: @sessions
  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  defp broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :triage_changed)

  ## Settings

  def dry_run?, do: Tasks.option(@id, "dry_run", false) == true

  def set_dry_run(on?) when is_boolean(on?) do
    Tasks.put_option(@id, "dry_run", on?)
    broadcast()
  end

  def model, do: Tasks.option(@id, "model", "claude-opus-5-6")

  @doc "The repositories where Koba makes the ticket of a new problem by itself."
  def auto_ticket, do: Tasks.option(@id, "auto_ticket", [])

  def set_auto_ticket(repository, on?) do
    config = Workspace.config()

    case Config.find(config, repository) do
      nil ->
        {:error, "This repository is not in koba.json"}

      entry ->
        name = entry["repository"]
        others = Enum.reject(auto_ticket(), &(&1 == name))

        Tasks.put_option(
          @id,
          "auto_ticket",
          if(on?, do: Enum.sort([name | others]), else: others)
        )

        broadcast()
        :ok
    end
  end

  ## What the page reads

  @doc "The events, the open ones and the worst first. `states` is a list, or nil for all."
  def events(states \\ nil, limit \\ 200) do
    Repo.all(
      from e in Event,
        where: ^is_nil(states) or e.state in ^(states || []),
        order_by: [
          asc:
            fragment(
              "array_position(ARRAY['new','triaged','known','ticket','ignored'], ?)",
              e.state
            ),
          desc: e.score,
          desc: e.last_at
        ],
        limit: ^limit
    )
  end

  def get(id) do
    case Ecto.Type.cast(:id, id) do
      {:ok, id} when id in 1..9_000_000_000_000_000_000 -> Repo.get(Event, id)
      _ -> nil
    end
  end

  @doc "Adds `:ticket` to each event: the draft or the ticket of its plan, or nil."
  def with_tickets(events) do
    plans = Source.plans(Enum.map(events, &Event.key/1))

    for event <- events do
      ticket =
        with %{} = plan <- plans[Event.key(event)], %{} = item <- Source.item(plan) do
          %{
            state: item.state,
            number: item.number,
            url: item.url,
            path: Source.path(plan),
            error: item.error
          }
        else
          _ -> nil
        end

      {event, ticket}
    end
  end

  ## What the owner does

  @doc "Makes the ticket of an event in the backlog of its repository, or gives the one that exists."
  def ticket(id) do
    with %Event{} = event <- get(id) || {:error, "Koba does not have this event any more"},
         {:ok, plan, _new} <- Source.draft(source(event)),
         {:ok, item} <- create(plan) do
      save(event, state: "ticket")
      {:ok, item}
    end
  end

  @doc "Makes only the draft, so that the owner can change it on the page Plan."
  def draft(id) do
    with %Event{} = event <- get(id) || {:error, "Koba does not have this event any more"},
         {:ok, plan, _new} <- Source.draft(source(event)) do
      broadcast()
      {:ok, plan}
    end
  end

  @doc "The owner does not want a triage of this event. It stays, so that it does not come again as a new one."
  def ignore(id), do: state(id, "ignored")

  @doc "Takes an ignored event back. The next run triages it again."
  def again(id), do: state(id, "new")

  defp state(id, state) do
    case get(id) do
      nil -> {:error, "Koba does not have this event any more"}
      event -> {:ok, save(event, state: state)}
    end
  end

  defp create(plan) do
    item = Source.item(plan)
    target = Source.target(plan)

    cond do
      item == nil ->
        {:error, "The draft of this event is gone. Close its plan, and try again."}

      item.state in ["backlog", "todo"] ->
        {:ok, item}

      item.state != "draft" ->
        {:error, item.error || "Koba makes the ticket now"}

      target == nil ->
        {:error, "The repository has no tracker in koba.json"}

      true ->
        with :ok <- Planner.create(item, target, "backlog"), do: {:ok, Planner.item(item.id)}
    end
  end

  @doc "The source of an event for `Koba.Planner.Source`. All of its text is data."
  def source(event) do
    triage = event.triage || %{}

    lines =
      for {name, key} <- [
            {"What is broken", "broken"},
            {"For whom", "for_whom"},
            {"How bad", "severity"},
            {"Probable cause", "cause"},
            {"How to see it again", "see_again"},
            {"Next step", "next_step"},
            {"What is missing", "missing"}
          ],
          value = triage[key],
          is_binary(value) and value != "",
          do: "#{name}: #{value}"

    times = if event.count == 1, do: "one time", else: "#{event.count} times"

    %{
      key: Event.key(event),
      kind: "triage",
      repository: event.repository,
      title: triage["broken"] || event.title,
      text:
        Enum.join(
          ["Koba saw this #{times}, from #{Enum.join(event.sources, " and ")}." | lines],
          "\n"
        ),
      time: event.last_at,
      evidence:
        Enum.join(Enum.reject([event.text, triage["evidence"]], &(&1 in [nil, ""])), "\n\n"),
      path: "/triage"
    }
  end

  ## The run

  @doc "`parts` replaces the outside world in tests: `:sources`, `:collect`, `:judge`, and `:comment`."
  def run(run, _task, parts \\ %{}) do
    parts =
      Map.merge(
        %{
          sources: &Sources.all/1,
          collect: &Collector.collect/2,
          judge: &judge/2,
          comment: &GitHub.comment/3
        },
        parts
      )

    dry? = dry_run?() or match?(%{"dry_run" => true}, run.choice)
    config = Workspace.config()

    with {:ok, _, {found, errors}} <-
           Program.step(run, "sources", fn _ -> read(parts, config) end),
         {:ok, _, due} <- Program.step(run, "events", fn _ -> merge(found, dry?) end) do
      chosen = Enum.take(due, @sessions)

      numbers = %{
        "dry_run" => dry?,
        "found" => length(found),
        "source_errors" => errors,
        "wait" => length(due) - length(chosen)
      }

      if dry? do
        text = "A dry run starts no session, and it writes nothing"
        Program.skip(run, ["triage", "drafts"], text)
        Program.keep(run, Map.put(numbers, "would_triage", Enum.map(chosen, &short/1)))
      else
        triaged = triage(run, chosen, config, parts)
        done = drafts(run, triaged, parts)

        Program.keep(
          run,
          Map.merge(numbers, %{
            "triaged" => Enum.map(triaged, &short(elem(&1, 0))),
            "done" => done
          })
        )
      end

      broadcast()
      :ok
    end
  end

  defp read(parts, config) do
    {found, errors} = parts.sources.(config)
    problems = if length(found) == 1, do: "1 problem", else: "#{length(found)} problems"
    more = if errors == [], do: "", else: ". #{length(errors)} reads gave an error"
    {:ok, problems <> more, {found, Enum.take(errors, 20)}}
  end

  defp short(event) do
    %{
      "id" => event.id,
      "repository" => event.repository,
      "title" => event.title,
      "sources" => event.sources,
      "times" => event.count
    }
  end

  # One event for each fingerprint. A dry run changes nothing in the table.
  defp merge(found, dry?) do
    now = DateTime.utc_now(:second)
    groups = Enum.group_by(found, & &1.fingerprint)

    known =
      Map.new(
        Repo.all(from e in Event, where: e.fingerprint in ^Map.keys(groups)),
        &{&1.fingerprint, &1}
      )

    events =
      for {fingerprint, parts} <- groups do
        changes = together(parts)
        old = known[fingerprint]
        sources = Enum.uniq(((old && old.sources) || []) ++ changes.sources) |> Enum.sort()

        fields = [
          sources: sources,
          count: changes.count,
          last_at: latest(old && old.last_at, changes.last_at),
          first_at: earliest(old && old.first_at, changes.first_at),
          score: score(sources, changes.count, old && old.triage),
          version: changes.version || (old && old.version),
          url: changes.url || (old && old.url),
          place: changes.place || (old && old.place)
        ]

        event =
          (old || struct(Event, Map.take(changes, ~w(repository project title text fingerprint)a)))
          |> Ecto.Changeset.change(fields)

        event =
          if dry?, do: Ecto.Changeset.apply_changes(event), else: Repo.insert_or_update!(event)

        %{event | detail: changes.detail}
      end

    open = open_tickets(events)
    due = events |> Enum.filter(&due?(&1, open, now)) |> Enum.sort_by(&{-&1.score, &1.first_at})
    new = Enum.count(events, &(&1.sessions == 0))
    {:ok, "#{length(events)} events, #{new} without a triage, #{length(due)} for a model", due}
  end

  # The source that says most is first: a failed run, then an error of Sentry, a failed check, and an issue.
  defp together(parts) do
    [first | _] =
      parts =
      Enum.sort_by(
        parts,
        &Enum.find_index(~w(actions sentry check issue), fn s -> s == &1.source end)
      )

    %{
      repository: first.repository,
      project: Enum.find_value(parts, & &1[:project]),
      title: first.title,
      text: Collector.clean(first.text),
      fingerprint: first.fingerprint,
      sources: parts |> Enum.map(& &1.source) |> Enum.uniq(),
      count: parts |> Enum.map(& &1.count) |> Enum.max(),
      first_at: parts |> Enum.map(& &1.first_at) |> Enum.min(DateTime),
      last_at: parts |> Enum.map(& &1.last_at) |> Enum.max(DateTime),
      version: Enum.find_value(parts, & &1.version),
      url: Enum.find_value(parts, & &1.url),
      place: Enum.find_value(parts, & &1.place),
      detail:
        Enum.reduce(
          Enum.reverse(parts),
          %{},
          &Map.merge(&2, Map.reject(&1.detail, fn {_, v} -> v == nil end))
        )
    }
  end

  defp latest(nil, time), do: time
  defp latest(old, time), do: Enum.max([old, time], DateTime)
  defp earliest(nil, time), do: time
  defp earliest(old, time), do: Enum.min([old, time], DateTime)

  @base %{"actions" => 30, "sentry" => 30, "check" => 20, "issue" => 10}
  @severity %{"critical" => 40, "high" => 25, "medium" => 10, "low" => 0}

  @doc "A higher number is a worse problem: the source, how often, how many sources, and the last triage."
  def score(sources, count, triage \\ nil) do
    base = sources |> Enum.map(&Map.get(@base, &1, 0)) |> Enum.max(fn -> 0 end)

    base + 2 * min(count, 10) + 10 * (length(sources) - 1) +
      Map.get(@severity, (triage || %{})["severity"], 0)
  end

  # The open tickets of the repositories whose events have a ticket.
  defp open_tickets(events) do
    for repository <-
          events
          |> Enum.filter(&(&1.state == "ticket"))
          |> Enum.map(& &1.repository)
          |> Enum.uniq(),
        into: %{} do
      {repository,
       for(ticket <- Board.report([repository]).tickets, do: to_string(ticket.number))}
    end
  end

  @doc false
  def due?(%{state: "ignored"}, _open, _now), do: false
  def due?(%{sessions: 0}, _open, _now), do: true
  def due?(%{state: "new"}, _open, _now), do: true

  def due?(event, open, now) do
    much_more? = event.count >= @much_more * max(event.triaged_count || 1, 1)
    much_more? or back?(event, open, now)
  end

  # The ticket closed, and the problem came again after the triage. A new ticket is not in the last read yet.
  defp back?(%{state: "ticket", triaged_at: %DateTime{} = at} = event, open, now) do
    number =
      case Source.plan(Event.key(event)) do
        nil -> nil
        plan -> (Source.item(plan) || %{number: nil}).number
      end

    number != nil and number not in Map.get(open, event.repository, []) and
      DateTime.diff(now, at, :second) > 3_600 and DateTime.compare(event.last_at, at) == :gt
  end

  defp back?(_event, _open, _now), do: false

  # One event after the other, so that the model has one session at a time here.
  defp triage(run, chosen, config, parts) do
    result =
      Program.step(run, "triage", fn _ ->
        triaged =
          for event <- chosen do
            Trace.span("triage", event.title, fn _ -> one(event, config, parts) end)
          end

        good = for {:ok, event, data} <- triaged, do: {event, data}
        sessions = if length(chosen) == 1, do: "1 session", else: "#{length(chosen)} sessions"
        {:ok, "#{sessions}, #{length(good)} with a triage", good}
      end)

    case result do
      {:ok, _, good} -> good
      _ -> []
    end
  end

  defp one(event, config, parts) do
    data = parts.collect.(event, config)
    answer = Lanes.run("model", fn -> parts.judge.(model(), data) end)
    now = DateTime.utc_now(:second)

    case answer do
      {:ok, triage, cost} ->
        triage = Map.put(triage, "similar_issues", data.similar_issues)

        event =
          save(event,
            triage: triage,
            state: if(event.state in ["ticket", "known"], do: event.state, else: "triaged"),
            triaged_count: event.count,
            triaged_at: now,
            sessions: event.sessions + 1,
            score: score(event.sources, event.count, triage)
          )

        {{:ok, event, data}, attributes: %{"cost in USD" => cost, "model" => model()}}

      {:error, text} ->
        save(event,
          sessions: event.sessions + 1,
          triage: Map.put(event.triage || %{}, "error", text)
        )

        {{:error, text}, state: "failed", log: text}
    end
  end

  defp judge(model, data), do: Judge.judge(model, data)

  defp drafts(run, triaged, parts) do
    result =
      Program.step(run, "drafts", fn _ ->
        done = for {event, data} <- triaged, do: next(event, data, parts)

        {:ok,
         done |> Enum.frequencies() |> Enum.map_join(", ", fn {what, n} -> "#{n} #{what}" end),
         done}
      end)

    case result do
      {:ok, _, done} -> Enum.frequencies(done)
      _ -> %{}
    end
  end

  # A known problem gets one comment on its issue. A new one gets a draft, and a ticket when the rule permits it.
  defp next(event, data, parts) do
    detail = event.detail || %{}
    similar = for issue <- data.similar_issues, issue.state == "open", do: issue.number

    known =
      detail[:issue] || (event.triage["known_issue"] in similar && event.triage["known_issue"])

    cond do
      known ->
        comment(save(event, state: "known", known_issue: known), parts)
        "known"

      true ->
        case Source.draft(source(event)) do
          {:ok, plan, _} ->
            if event.repository in auto_ticket() and match?({:ok, _}, create(plan)) do
              save(event, state: "ticket")
              "ticket"
            else
              "draft"
            end

          {:error, _text} ->
            "without a draft"
        end
    end
  end

  # After a try, Koba does not try again: an answer that did not arrive can be a comment that exists.
  defp comment(%{commented_at: nil} = event, parts) do
    if TrackerWrites.on?(event.repository) and github?(event) do
      event = save(event, commented_at: DateTime.utc_now(:second))

      note =
        case parts.comment.(event.repository, event.known_issue, comment_text(event)) do
          {:ok, url} -> url
          {:error, text} -> "Koba could not add the comment: #{text}"
        end

      save(event, triage: Map.put(event.triage || %{}, "comment", note))
    else
      event
    end
  end

  defp comment(event, _parts), do: event

  # A number of Linear has letters, and this comment is only for GitHub.
  defp github?(event), do: event.known_issue =~ ~r/\A\d+\z/

  @doc "The comment for an issue that already has the problem. A repository gets only its own data."
  def comment_text(event) do
    triage = event.triage || %{}
    times = if event.count == 1, do: "one time", else: "#{event.count} times"

    lines =
      for {name, key} <- [
            {"Probable cause", "cause"},
            {"How bad", "severity"},
            {"How to see it again", "see_again"},
            {"Next step", "next_step"},
            {"What is missing", "missing"}
          ],
          value = triage[key],
          is_binary(value) and value != "",
          do: "- #{name}: #{value}"

    """
    Koba made a triage of this problem. It saw the problem #{times}, from: #{Enum.join(event.sources, ", ")}.

    #{triage["broken"] || event.title}

    #{Enum.join(lines, "\n")}

    A program of Koba wrote this comment. It starts no correction.
    """
  end

  defp save(event, changes) do
    detail = event.detail
    event = event |> Ecto.Changeset.change(changes) |> Repo.update!()
    broadcast()
    %{event | detail: detail}
  end

  @doc "What Koba does in a step, as text for the page."
  def code(_task, "sources") do
    """
    GET /repos/<owner>/<name>/actions/runs?branch=<default branch>   # the newest run of each workflow
    GET /repos/<owner>/<name>/actions/runs/<run>/jobs                 # the failed job, and the end of its log
    GET <Sentry>/api/0/organizations/<organization>/issues/?query=is:unresolved   # only with a token
    # The open findings of the checks of Koba, and the open tickets without a priority, an assignee, or a status.
    """
  end

  def code(_task, "triage"),
    do: Enum.join(Enum.map(Judge.command(model()), &if(&1 == "", do: ~s(""), else: &1)), " ")

  def code(_task, _key), do: nil
end
