defmodule Koba.Api.Answer do
  @moduledoc """
  The answers of the API as maps, from the same functions as the pages. Each map names its fields, so
  a new column of a table stays in Koba. Only `read_ticket/2` starts a read of a tracker, and none of Git.
  """

  alias Koba.{Board, Flow, Observer, Work}
  alias Koba.Work.{Permission, Questions, Scope, Story}

  # A path of this computer, by the first folder of a full path. An address of a web page, such as
  # `/api/status`, is not one.
  @path ~r{(?<![\w.~/-])(?:file://)?(?:~|/(?:Users|home|root|private|tmp|var|opt|etc|usr|Library|Applications|Volumes|mnt|srv))/(?:\\ |[^\s"'`<>()\[\]\{\},;])*(?<![.:!?])}u

  @doc "The numbers of Home."
  def status do
    work = work()
    board = board([], work)

    %{
      version: to_string(Application.spec(:koba, :vsn)),
      read_at: board.read_at,
      questions: length(questions().questions),
      # What is paused, and the last update of this Koba. See `docs/specs/k87-pause-and-update.md`.
      queue: Work.setting().queue,
      paused: paused(work),
      update: update(),
      repositories:
        for repository <- board.repositories do
          %{
            name: repository.name,
            open: repository.open,
            started: repository.active,
            waiting: repository.waiting,
            in_work: repository.in_work
          }
        end
    }
  end

  defp pause_of(%{pause: nil}), do: nil
  defp pause_of(%{pause_by: "aside"}), do: "set_aside"
  defp pause_of(%{pause: pause}), do: pause

  # The open runs with a pause, the oldest pause first.
  defp paused(work) do
    for {_id, %{pause: "" <> pause} = run} <- work.active do
      %{
        repository: run.repository,
        number: number(run.number),
        title: run.title,
        step: run.step,
        pause: if(run.pause_by == "aside", do: "set_aside", else: pause),
        by: run.pause_by,
        since: run.paused_at
      }
    end
    |> Enum.sort_by(&((&1.since && DateTime.to_unix(&1.since)) || 0))
  end

  # A read of the state never stops the status.
  defp update do
    Koba.LocalUpdate.state()
  rescue
    _error -> %{"state" => "none"}
  end

  @doc "The open tickets of all repositories, or of this one."
  def tickets(repository \\ nil) do
    work = work()
    board = board(List.wrap(repository), work)

    tickets =
      for ticket <- board.tickets do
        run = Work.of(work.active, ticket)

        ticket
        |> about(Work.step(work.active, ticket))
        |> Map.put(:agent, run && run.state)
        |> Map.put(:pause, run && pause_of(run))
      end

    %{read_at: board.read_at, tickets: tickets}
  end

  @doc "One ticket with its newest run. `number` is a text, as in the address of its page."
  def ticket(repository, number) do
    with {:ok, ticket} <- Board.ticket(repository, number(number)) do
      # The runs come first, so that a run at its end never has the state from before it.
      runs = Work.runs(repository, ticket.number)
      work = work()
      ticket = Board.with_agent(ticket, work)
      step = Work.step(work.active, ticket)
      story = Story.read(List.first(runs))
      last = Observer.One.last(repository, ticket.number)

      {:ok,
       ticket
       |> about(step)
       |> Map.merge(%{
         read_at: last.read_at,
         read_error: last.problem && words(last.problem),
         # The workspace of the newest run, or the one that a start now gets (#122).
         workspace_id: workspace_id(ticket.repository, runs),
         # Only the number and the accounts of the comments that Koba left out. See `Koba.Trusted`.
         author: Map.get(ticket, :author),
         omitted_comments: Map.get(ticket, :omitted),
         # Who else is an assignee, and what Koba wrote or waits to write to the tracker.
         other_assignees: Koba.TrackerWrites.others(ticket),
         tracker_writes:
           for(
             line <- Koba.TrackerWrites.lines(repository, ticket.number),
             do: Map.delete(line, :id)
           ),
         step: step,
         rule: ticket.finding.rule,
         quote: ticket.finding.quote,
         since: ticket.finding.since,
         source_url: ticket.finding.source_url,
         missing_releases: ticket.finding.missing_releases,
         pulls: Enum.map(ticket.pulls, &pull/1),
         run: run(runs, story),
         # The added and removed lines of each group, or nil when Koba did not count them. See K88.
         lines: story && story.lines,
         growth: story && story.growth,
         open_criteria: open_criteria(Work.of(work.active, ticket), ticket),
         closed_questions: closed(repository, ticket.number),
         earlier_runs: runs |> Enum.drop(1) |> Enum.map(&short/1),
         questions: questions(Work.of(work.asking, ticket), runs, story)
       })}
    end
  end

  @doc """
  Reads this ticket from its tracker now, and gives the same answer. After a read that failed or that was too early,
  `read_error` says why, and the rest is the old state. See `docs/specs/k90-one-true-state.md`.
  """
  def read_ticket(repository, number) do
    name = Observer.known(repository)
    result = if name, do: Observer.One.read(name, number), else: {:error, :not_found}

    case {ticket(name || repository, number), result} do
      {{:ok, answer}, :ok} -> {:ok, answer}
      {{:ok, answer}, {:error, reason}} -> {:ok, %{answer | read_error: words(reason)}}
      {_, {:error, reason}} when is_tuple(reason) -> {:error, "too_early", words(reason)}
      {_, {:error, "" <> reason}} -> {:error, "tracker", words(reason)}
      _ -> {:error, "not_found", "Koba does not know this ticket."}
    end
  end

  defp words(reason), do: clean(Observer.One.text(reason))

  defp workspace_id(_repository, [%{workspace_id: "" <> id} | _]), do: id

  defp workspace_id(repository, _runs),
    do: Koba.Workspaces.Identity.id(Application.fetch_env!(:koba, :workspace), repository)

  @doc "The questions that wait for the owner, in the order of Home."
  def questions do
    questions =
      Work.asking()
      |> Map.values()
      |> Enum.sort_by(& &1.run.changed_at, DateTime)
      |> Enum.flat_map(&asked/1)

    %{questions: questions}
  end

  @doc "A run with its ID, and its phase on the page."
  def run(run) do
    run
    |> short()
    |> Map.merge(%{id: run.id, phase: Work.phase(run, Questions.open(run)), step: run.step})
  end

  @doc "A text of an agent without the paths of this computer."
  def clean(text) when is_binary(text), do: String.replace(text, @path, "[path]")
  def clean(nil), do: nil

  @doc "The agents, as `KobaWeb.WorkHook` gives them to a page."
  def work, do: %{active: Work.active(), asking: Work.asking()}
  defp board(only, work), do: only |> Board.report() |> Board.with_agents(work)

  @doc "GitHub has 7, and Linear has APP-7."
  def number(number),
    do: if(number =~ ~r/\A\d+\z/, do: String.to_integer(number), else: number)

  @doc "The fields that each list of tickets has."
  def about(ticket, step) do
    %{
      repository: ticket.repository,
      number: ticket.number,
      title: ticket.title,
      url: ticket.url,
      state: ticket.finding.state,
      # The state keeps its name for programs. This text says the same as the pages (#75).
      text: Koba.Tickets.Finding.text(ticket.finding),
      waiting_for: ticket.finding.waiting_for,
      step: step && Map.take(step, [:number, :name])
    }
  end

  defp pull(pull) do
    pull
    |> Map.take([:repository, :number, :title, :url, :state, :reasons, :base, :at])
    |> Map.put(:place, pull.place && Flow.text(pull.place))
  end

  defp run([], _story), do: nil

  defp run([run | _], story),
    do: run |> run() |> Map.put(:steps, story && Enum.map(story.steps, &step/1))

  # `use` is the text that the pages show: tokens for a subscription, and dollars for an API key. `cost` has
  # only the dollars that an API key pays, and it is nil when a subscription pays (#168).
  defp short(run) do
    {use, cost} = Koba.RunsReview.Usage.run_use(run)

    run
    |> Map.take([:state, :started_at, :finished_at])
    |> Map.merge(%{cost: cost, use: use})
  end

  # Each try used its time and its cost, also a try that does not count any more.
  defp step(step) do
    tries = Enum.map(step.tries, &elem(&1, 1))
    parts = Koba.RunsReview.Usage.parts(tries)

    %{
      number: step.number,
      name: step.name,
      state: step.state,
      # The message of a try can be the text of its session, so only the result counts here.
      summary: clean(step.attempt && step.attempt.handoff["summary"]),
      tries: length(tries),
      decisions: for(d <- step.decisions, do: %{text: clean(d.text), reason: clean(d.reason)}),
      seconds: tries |> Enum.map(& &1.worked) |> Enum.sum(),
      # Only the dollars that an API key pays (#168).
      cost: Koba.RunsReview.Usage.dollars(parts),
      use: Koba.RunsReview.Usage.cost_text(parts)
    }
  end

  # Only a run at its last step says what is open.
  defp open_criteria(run, %{finding: %{state: :run_ended_ticket_open}} = ticket) do
    for criterion <- Scope.open(run, ticket) do
      %{
        id: criterion["id"],
        text: clean(criterion["text"]),
        reason: clean(criterion["reason"])
      }
    end
  end

  defp open_criteria(_run, _ticket), do: []

  # A second answer is not the same as a wrong ID.
  defp closed(repository, number) do
    ids =
      for question <- Questions.of_ticket(repository, number),
          question.state != "open",
          do: question.id

    Enum.sort(ids)
  end

  defp questions(%{} = asking, _runs, _story), do: asked(asking)

  # Koba still works on the steps before the one that needs the answer.
  defp questions(nil, [run | _], %{questions: questions}),
    do: asked(%{run: run, questions: questions, texts: []})

  defp questions(nil, _runs, _story), do: []

  # A question of a terminal has only its text.
  defp asked(%{run: run, questions: [], texts: texts}),
    do:
      for(
        text <- texts,
        do: question(run, %{id: nil, needed_step: nil, asked_at: nil}, %{"question" => text})
      )

  defp asked(%{run: run, questions: questions}),
    do: Enum.map(questions, &question(run, &1, &1.parts))

  defp question(run, question, parts) do
    recommended = parts["recommended"]

    %{
      id: question.id,
      repository: run.repository,
      number: number(run.number),
      title: run.title,
      needed_step: question.needed_step,
      asked_at: question.asked_at,
      question: clean(parts["question"]),
      why_now: clean(parts["why_now"]),
      facts:
        for fact <- parts["facts"] || [] do
          %{text: clean(fact["text"]), file: clean(fact["file"]), url: fact["url"]}
        end,
      answers:
        for answer <- parts["answers"] || [] do
          %{
            name: clean(answer["name"]),
            result: clean(answer["result"]),
            can_undo: answer["can_undo"]
          }
        end,
      recommended:
        recommended &&
          %{answer: clean(recommended["answer"]), reason: clean(recommended["reason"])},
      waits: clean(parts["waits"]),
      continues: clean(parts["continues"]),
      # The page shows a difference of a control file or the results of an agent, and the API does not.
      on_page: is_map_key(parts, "control") or is_map_key(parts, "results"),
      only_page: not Permission.answer?(question)
    }
  end
end
