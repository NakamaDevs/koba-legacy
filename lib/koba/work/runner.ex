defmodule Koba.Work.Runner do
  @moduledoc """
  Takes a run with steps from one step to the next. See `docs/specs/k23-steps-to-the-end.md`.

  The database has all that it needs, so it can go on after a new start of Koba. Two processes can
  look at the same end of a step: the database accepts only one next attempt. On Rex, each attempt
  is a program in its own tab, and goes on without Koba. Headless, this process waits for it.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Command, Database, Instructions, Repo, Work, Workspace}
  alias Koba.Flow.{Detached, Engine}
  alias Koba.Tasks.Lanes

  alias Koba.Work.{
    Acceptance,
    Attempt,
    Attempts,
    ControlFile,
    Decision,
    Events,
    Evidence,
    Heavy,
    Messages,
    Models,
    Next,
    Notice,
    Outcome,
    Profiles,
    Questions,
    Queue,
    Rex,
    RexScope,
    Run,
    Scope,
    SecondReview,
    Server,
    Steps,
    Worktree
  }

  # The seconds after which Koba ends an attempt. `silent` is for a session without a new line, `tool`
  # for one tool or one program, and `attempt` for all its work. After `person`, Koba tells the owner
  # that another person did not act, and after `rex` the page says that Rex does not answer.
  @limits %{
    silent: 15 * 60,
    tool: 60 * 60,
    attempt: 4 * 60 * 60,
    person: 24 * 60 * 60,
    rex: 5 * 60
  }
  @programs %{
    1 => "koba:ticket",
    6 => "koba:base",
    8 => "koba:commit",
    9 => "koba:checks",
    12 => "koba:pull-request",
    13 => "koba:main",
    14 => "koba:tests",
    20 => "koba:report"
  }
  @owner [15, 18]
  @stop %{
    "name" => "Stop",
    "result" => "The agent stops. Its worktree stays.",
    "can_undo" => true
  }

  @remind "Koba has no handoff of this step. Give your result now, with the tool StructuredOutput."
  @again "Koba started again, so your program ended. Go on with this step. At the end, give your " <>
           "result with the tool StructuredOutput."
  @go_on "Claude works again. Go on with this step. At the end, give your result with the tool " <>
           "StructuredOutput."

  defp limits, do: Map.merge(@limits, Application.get_env(:koba, :work_limits, %{}))

  ## From step to step

  @doc "Starts what comes next. With `:step`, it starts this step."
  def go(run, options \\ [])
  def go(%{engine: "flow"} = run, options), do: Engine.go(run, options)
  def go(run, options), do: take_turn(run, options)

  # The attempt ended. A durable run takes its next turn itself, see `Koba.Flow.Engine`.
  defp next(%{engine: "flow"}), do: :ok
  defp next(run), do: go(run)

  @doc false
  def take_turn(run, options) do
    run = Work.get(run.id)
    # A paused run starts nothing. "Continue" calls this again. See `Koba.Work.Pause`.
    if run.finished_at == nil and run.pause == nil, do: decide(run, options), else: :ok
  end

  defp decide(run, options) do
    attempts = Attempts.list(run)
    questions = Questions.all(run)

    case Instructions.read(run.repository) do
      {:ok, %{note: nil} = instructions} ->
        # The steps that the run saved at its start, from `.koba/steps.json`. See `Koba.Work.StepsList`.
        instructions = Koba.Work.StepsList.into(instructions, run)
        # The owner can correct this during the run.
        unchecked? = unchecked?(run.repository, run.parts, instructions)

        run =
          if run.unchecked == unchecked?, do: run, else: Work.update(run, unchecked: unchecked?)

        gaps = Scope.gaps(run, attempts)
        step = first(options[:step] || after_answer(questions, attempts), gaps)

        decision =
          if step && !Attempts.open(attempts),
            do: {:start, step},
            else:
              Next.after_last(
                attempts,
                next_options(run, attempts, questions, instructions, gaps)
              )

        act(decision, %{run | chosen_step: options[:step]}, attempts, instructions)

      # Without the files, Koba could use its own program for a push that the repository forbids.
      {:ok, %{note: note}} ->
        stop(run, "failed", "Koba could not read the instructions of the repository. #{note}")

      {:error, message} ->
        stop(run, "failed", message)
    end
  end

  # No step goes around a criterion that Triage or the spec left out.
  defp first(step, {at, _, _}) when step != nil and step > at, do: at
  defp first(step, _gaps), do: step

  @doc """
  If step 9 has nothing to run, because the repository has no checks and names no program. Koba then
  has no evidence, and asks the owner before the first push.
  """
  def unchecked?(repository, parts, instructions) do
    programs(%{repository: repository, parts: parts}, 9, instructions) == [{".", @programs[9]}] and
      Evidence.checks(repository) == []
  end

  defp next_options(run, attempts, questions, instructions, gaps) do
    [
      gaps: gaps,
      not_needed: not_needed(run, attempts, instructions) ++ Koba.Work.StepsList.removed(run),
      order: Koba.Work.StepsList.order(run),
      missing_evidence: Koba.Work.StepsList.missing(run, attempts),
      needed_steps:
        for(q <- questions, q.state == "open", not Evidence.koba?(q), do: q.needed_step),
      review_valid?: Evidence.review_valid?(attempts),
      checks_valid?: Evidence.checks_valid?(attempts),
      second_review?: SecondReview.needed?(attempts),
      for_owner: Acceptance.for_owner(attempts),
      from:
        questions
        |> Enum.filter(&(limit?(&1) and &1.state != "open"))
        |> Enum.map(& &1.line)
        |> Enum.max(fn -> 0 end)
    ]
  end

  defp limit?(question),
    do: question.reason in ~w(koba:limit koba:evidence koba:control koba:results koba:scope)

  # The owner answered what Koba asked after the last attempt, so this step starts.
  defp after_answer(questions, attempts) do
    question =
      Enum.find(
        questions,
        &(limit?(&1) and &1.state != "open" and &1.answer != nil and
            (&1.line == length(attempts) or changed_answer?(&1, attempts)))
      )

    cond do
      question == nil -> nil
      question.answer in ["Do it", "Go on"] -> question.needed_step
      question.reason == "koba:results" and question.answer == "Accept" -> question.needed_step
      # The owner starts the run again, and still has to decide about the file.
      question.reason == "koba:control" and question.answer == "Stop" -> question.needed_step
      true -> question.parts["again"] || question.needed_step
    end
  end

  # The owner changed the answer about a control file, and Koba stopped what came after the question.
  defp changed_answer?(%{reason: "koba:control", line: line}, attempts) do
    later = Enum.drop(attempts, line)
    later != [] and Enum.all?(later, &(&1.state == "stopped"))
  end

  defp changed_answer?(_question, _attempts), do: false

  @doc """
  If the owner can still change the answer to this question about a control file: the answer was not a
  stop, and no commit and no action came after it. See `docs/specs/k28-ask-at-once.md`.
  """
  def can_change?(
        %{reason: "koba:control", state: "answered", answer: answer} = question,
        attempts
      )
      when answer != "Stop" do
    later = Enum.drop(attempts, question.line)

    not Enum.any?(later, fn attempt ->
      (attempt.step == 8 and attempt.state in ~w(done nothing_to_do)) or
        (Evidence.acts?(attempt.step) and attempt.kind == "program" and
           attempt.state != "returned")
    end)
  end

  def can_change?(_question, _attempts), do: false

  @doc """
  Opens the question about a control file again. The caller stopped the open attempt first. The files get
  the text that the gate saw, so "Take it out" is undone, and the owner decides again.
  """
  def change_answer(run, question) do
    restored = restore(run, question.parts["control"])
    Questions.reopen([%{question | selected: nil}])

    message =
      "You can answer the question about the control files again." <>
        if(restored == :ok, do: "", else: " Koba could not put the files back: #{restored}")

    Work.update(run, state: "waits", message: message)
    :ok
  end

  defp restore(%{server: nil} = run, %{"commit" => "" <> commit, "files" => [_ | _] = files}) do
    folder = Path.join(run.clone, run.folder)
    words = ["git", "-C", folder, "checkout", commit, "--"] ++ Enum.map(files, &":(literal)#{&1}")

    case Command.run(words, timeout: 30, env: Work.environment()) do
      {_, 0} -> :ok
      {output, _} -> String.trim(output)
    end
  end

  defp restore(_run, _control),
    do: "the worktree is on another computer. Look at the files there."

  # Step 4 has no session: a question stops only the step that needs its answer.
  defp not_needed(run, attempts, instructions) do
    criteria = (Attempts.handoffs(attempts)[3] || %{})["criteria"] || []
    steps = Steps.list(run.repository, files(run, instructions))

    for step <- steps, not needed?(step, criteria, run, instructions), do: step.number
  end

  defp needed?(%{skip?: true}, _criteria, _run, _instructions), do: false

  defp needed?(step, criteria, run, instructions) do
    text? = step.from != :koba or Enum.any?(step.files, &(&1.text != "" and not &1.skipped))
    program? = Steps.programs(step.number, files(run, instructions)) != []

    case step.number do
      4 -> program?
      15 -> program? or Enum.any?(criteria, & &1["owner"])
      17 -> program?
      number when number in [16, 18] -> program? or text?
      _ -> true
    end
  end

  defp files(run, instructions),
    do: List.wrap(instructions.parent) ++ Instructions.parts(instructions.children, run.parts)

  defp programs(run, step, instructions) do
    case Steps.programs(step, files(run, instructions)) do
      [] ->
        if @programs[step], do: [{".", @programs[step]}], else: []

      own ->
        for %{part: part, program: program} <- own,
            do: {if(part == "", do: ".", else: part), program}
    end
  end

  # Each step needs the worktree, and a look opens no tab.
  defp act({action, _} = decision, run, attempts, instructions)
       when action in [:start, :claude, :fix, :break, :verify, :owner] do
    if problem = Worktree.refusal(run),
      do: stop(Work.get(run.id), "failed", problem),
      else: begin(decision, run, attempts, instructions)
  end

  defp act({:ask, kind, step, text}, run, attempts, _) do
    last = List.last(attempts)

    reason =
      if kind in [:evidence, :control, :results, :scope], do: to_string(kind), else: "limit"

    parts =
      case kind do
        :control ->
          control_parts(run, attempts, step, text)

        :results ->
          results_parts(run, last, step)

        :scope ->
          scope_parts(run, attempts, step)

        _ ->
          words = if kind == :evidence, do: all_in_words(last, text, attempts), else: text
          kind |> parts(run, last, step, in_words(words, attempts)) |> tried(kind, run, attempts)
      end

    Questions.ask_koba(run, last, reason, step, parts)
    run |> Work.update(state: "waits", message: text) |> Notice.stopped(:question)
  end

  defp act({:wait, :questions}, run, _, _) do
    run
    |> Work.update(state: "waits", message: "The next step needs your answer.")
    |> Notice.stopped(:question)
  end

  defp act({:wait, _}, _run, _, _), do: :ok

  # The run stays the agent of the ticket, as an agent with one conversation, so the ticket is "done".
  defp act(:done, run, attempts, _) do
    message = List.last(attempts).message
    # The program of step 20 already did this. Claude can also do this step, or nobody.
    {run, problem} = if run.left_open == nil, do: Scope.finish(run, attempts), else: {run, nil}
    # After the list of the open criteria, because only a complete ticket gets the state done.
    told = Koba.Work.Report.tell(run, attempts)

    # The status "Done" and the release on the board. They wait in the outbox when the tracker does not answer.
    if run.left_open == [], do: Koba.TrackerWrites.finished(run)
    message = [message, problem, told] |> Enum.filter(& &1) |> Enum.join(" ")
    run = Work.update(run, state: "waits", step: 20, step_text: nil, message: message)

    # All steps ended well, so the tabs of the steps and the session close. After an error they stay (#72).
    Koba.Work.Tabs.close_later(run)
    Notice.stopped(run, if(run.left_open == [], do: :done, else: :open))
  end

  defp begin({:start, step}, run, attempts, instructions) do
    run = Scope.start(run, step, attempts)
    programs = programs(run, step, instructions)

    cond do
      programs != [] -> start(run, attempts, step, "program", nil, instructions)
      # A session accepts what it can prove. The owner then tests only the rest. See `Koba.Work.Acceptance`.
      step == 15 -> claude(run, attempts, step, "claude", instructions)
      step in @owner -> owner(run, attempts, step, instructions)
      true -> claude(run, attempts, step, "claude", instructions)
    end
  end

  # The second sessions of the review, see `Koba.Work.SecondReview`.
  defp begin({role, step}, run, attempts, instructions) when role in [:break, :verify],
    do: second(run, attempts, step, to_string(role), instructions)

  defp begin({:owner, step}, run, attempts, instructions),
    do: owner(run, attempts, step, instructions)

  defp begin({:claude, step}, run, attempts, instructions),
    do: claude(run, attempts, step, "claude", instructions)

  defp begin({:fix, step}, run, attempts, instructions),
    do: claude(run, attempts, step, "fix", instructions)

  defp second(run, attempts, step, role, instructions) do
    case Work.step_prompt(run, step, attempts, instructions: instructions, role: role) do
      {:ok, prompt} -> start_step(run, attempts, step, "claude", prompt, instructions, role)
      {:error, message} -> stop(run, "failed", message)
    end
  end

  defp claude(run, attempts, step, kind, instructions) do
    prompt =
      if kind == "fix",
        do: Work.fix_prompt(run, attempts, instructions: instructions),
        else: Work.step_prompt(run, step, attempts, instructions: instructions)

    case prompt do
      {:ok, prompt} -> start(run, attempts, step, kind, prompt, instructions)
      {:error, message} -> stop(run, "failed", message)
    end
  end

  # A release of the queue can already have the commit of this ticket. Step 16 then makes no second one.
  # See decision 17 of `docs/specs/k86-release-in-the-queue.md`.
  defp start(run, attempts, 16, kind, prompt, instructions) when kind in ["program", "claude"] do
    case Koba.Releases.released(run, attempts) do
      nil -> start_step(run, attempts, 16, kind, prompt, instructions)
      task -> released(run, attempts, kind, task)
    end
  end

  defp start(run, attempts, step, kind, prompt, instructions),
    do: start_step(run, attempts, step, kind, prompt, instructions)

  defp released(run, attempts, kind, task) do
    fields = [
      state: "done",
      message:
        "The release #{task.version} already has the work of this ticket, so step 16 makes no other one.",
      handoff: %{"commit" => task.commit, "version" => task.version, "release_task" => task.id},
      finished_at: DateTime.utc_now(:second)
    ]

    result =
      Repo.transaction(fn ->
        with %Run{} <- lock(run.id),
             {:ok, attempt} <- Attempts.start(run, attempts, 16, kind, fields) do
          attempt
        else
          _ -> Repo.rollback(:exists)
        end
      end)

    case result do
      {:ok, _attempt} ->
        Work.broadcast()
        next(run)

      _ ->
        :ok
    end
  end

  defp start_step(run, attempts, step, kind, prompt, instructions, role \\ nil) do
    state = if kind == "program", do: "working", else: "starting"

    limit = if kind == "program", do: limit(run, step, instructions)

    model =
      if kind != "program",
        do:
          Models.choose(Work.setting().models, attempts, step, kind) ||
            Koba.Workspaces.Policy.model(run)

    fields = [state: state, prompt: prompt || "", limit: limit, asked_model: model]
    fields = if role, do: Keyword.put(fields, :role, role), else: fields

    fields =
      if run.place == "rex",
        do: Keyword.put(fields, :proof, %{"rex_launch" => "pending"}),
        else: fields

    # Before the transaction, because this can take a second.
    measure = if Heavy.heavy?(step, kind), do: Heavy.measure()

    case insert(run, attempts, step, kind, fields, measure) do
      # Jido saves this first, and then `work/1` starts the program.
      {:ok, _attempt} when run.engine == "flow" ->
        :ok

      {:ok, attempt} when run.place == "rex" ->
        initial_rex(run, attempts ++ [attempt], attempt, instructions)

      {:ok, attempt} ->
        launch(run, attempts ++ [attempt], attempt, "start", attempt.prompt, instructions)

      {:error, {:hold, reason}} ->
        queue(run, step, reason, Queue.held(reason))

      {:error, {:wait, reason}} ->
        queue(run, step, reason, nil)

      {:error, {:profile, message}} ->
        stop(run, "failed", message)

      # Each permitted subscription is at its limit. The step waits for the first reset, and nothing fails.
      {:error, {:quota, time}} ->
        queue(run, step, {:usage, time}, Queue.held({:usage, time}))

      # Another process was first, or the owner stopped the run.
      {:error, _} ->
        :ok
    end
  end

  # The step gets its place later, see `Koba.Work.Server`. A run that waits already keeps its turn.
  defp queue(run, step, reason, held) do
    Repo.transaction(fn ->
      with %Run{} = now <- lock(run.id) do
        Work.save(now,
          state: "starting",
          step: step,
          step_text: nil,
          events: [],
          message: if(held, do: Queue.step_text(step, reason), else: Heavy.text(step, reason)),
          queued_at: now.queued_at || DateTime.utc_now(),
          queued_step: run.chosen_step,
          held: held
        )
      end
    end)

    Work.broadcast()
    :ok
  end

  # The longest time that a file gives to its program. Without one, it is the limit of Koba.
  defp limit(run, step, instructions) do
    step
    |> Steps.programs(files(run, instructions))
    |> Enum.map(& &1.limit)
    |> Enum.reject(&is_nil/1)
    |> Enum.max(fn -> nil end)
  end

  # With a measure of the computer, the step also needs a place.
  defp insert(run, attempts, step, kind, fields, measure \\ nil) do
    result =
      Repo.transaction(fn ->
        with %Run{} = now <- lock(run.id),
             # The same lock as the pause, so no step starts after it.
             if(now.pause, do: Repo.rollback(:paused)),
             # A step of the owner is not work of Koba, so nothing holds it.
             hold = if(kind != "owner", do: Queue.hold(run, step, attempts, kind)),
             if(hold, do: Repo.rollback({:hold, hold})),
             reason = measure && Heavy.refusal(run, measure),
             if(reason, do: Repo.rollback({:wait, reason})),
             {:ok, attempt} <-
               Profiles.start(run, attempts, step, kind, [turn: run.turn] ++ fields) do
          # The step has its place now, so the page must not keep the reason of the wait (#115).
          if now.queued_at,
            do:
              Work.save(now,
                queued_at: nil,
                queued_step: nil,
                held: nil,
                message: "Step #{step} starts"
              )

          {attempt, now.queued_at}
        else
          {:error, {:profile, _} = reason} -> Repo.rollback(reason)
          {:error, {:quota, _} = reason} -> Repo.rollback(reason)
          _ -> Repo.rollback(:exists)
        end
      end)

    case result do
      {:ok, {attempt, queued_at}} ->
        Koba.Analytics.Collector.admitted(run, attempt, queued_at)
        {:ok, attempt}

      error ->
        error
    end
  end

  defp lock(id),
    do: Repo.one(from(r in Run, where: r.id == ^id and is_nil(r.finished_at), lock: "FOR UPDATE"))

  ## The questions of Koba

  defp parts(kind, run, last, step, text) do
    missing = (last.proof || %{})["missing"] || []
    data? = Enum.any?(missing, &(&1["reason"] == "destroys_data"))

    # The earliest step that can make a part of the evidence. Its session gets all that is missing.
    back =
      Enum.min(for(%{"step" => step} when is_integer(step) <- missing, do: step), fn -> nil end)

    url = "/tickets/#{run.repository}/#{run.number}"

    {question, yes, reason} =
      case kind do
        :evidence ->
          {"May Koba do this action without the evidence?",
           %{
             "name" => "Do it",
             "result" => "Koba does this action one time, for exactly this commit.",
             "can_undo" => false
           }, "The evidence is not complete, so look at the change first."}

        # Koba never goes around a rule, so no answer permits this.
        :refused ->
          {"A rule does not permit step #{step}. What does Koba do now?",
           %{
             "name" => "Go on",
             "result" =>
               "Koba starts the step again. This helps only after a change of the rule, or of " <>
                 "the program in .koba/steps/#{pad(step)}.md on the default branch.",
             "can_undo" => true
           }, "Change the rule or the program first. Then this goes on, and it undoes nothing."}

        _ ->
          {"May Koba go on with step #{step}?",
           %{
             "name" => "Go on",
             "result" => "Koba tries again, and counts its limits from the start.",
             "can_undo" => true
           }, "Koba can correct more, and this undoes nothing."}
      end

    again =
      if back,
        do: [
          %{
            "name" => "Try again",
            "result" => "Koba goes back to step #{back} to make the evidence.",
            "can_undo" => true
          }
        ],
        else: []

    recommended =
      cond do
        kind != :evidence -> "Go on"
        again != [] and not data? -> "Try again"
        true -> "Stop"
      end

    %{
      "question" => question,
      "why_now" => short(text, 600),
      "facts" => facts(kind, missing, last.message || text, url),
      "answers" => [yes] ++ again ++ [@stop],
      "recommended" => %{"answer" => recommended, "reason" => reason},
      "waits" => "Step #{step} and all steps after it.",
      "continues" => "Nothing. Koba waits for your answer.",
      # Where Koba goes on when the answer is not a yes for the action itself.
      "again" => back
    }
  end

  # Each condition that the gate misses is one fact, so the owner sees all of them.
  defp facts(:evidence, [_ | _] = missing, _text, url),
    do:
      for(
        %{"text" => text} <- Enum.take(missing, 8),
        do: %{"text" => short(text, 400), "url" => url}
      )

  defp facts(_kind, _missing, text, url), do: [%{"text" => short(text, 400), "url" => url}]

  # The owner reads what the criteria say, and not their identifiers.
  defp in_words("No evidence for " <> ids = text, attempts) do
    criteria = (Attempts.handoffs(attempts)[3] || %{})["criteria"] || []
    texts = Map.new(criteria, &{&1["id"], &1["text"]})
    ids = String.split(ids, ", ")

    if Enum.all?(ids, &texts[&1]),
      do: "No test or task proves this yet: #{Enum.map_join(ids, "; ", &texts[&1])}",
      else: text
  end

  defp in_words(text, _attempts), do: text

  # All that the gate misses, each part in the words of the owner.
  defp all_in_words(%{proof: %{"missing" => [_ | _] = missing}}, _text, attempts),
    do: Enum.map_join(missing, ". ", &in_words(&1["text"], attempts))

  defp all_in_words(_last, text, attempts), do: in_words(text, attempts)

  # The owner said "Go on", and the step failed again before it ended well. A third time gives the same.
  defp tried(parts, kind, run, attempts) when kind in [:failure, :refused] do
    step = List.last(attempts).step
    good = for a <- attempts, a.step == step, a.state in ~w(done nothing_to_do), do: a.position
    since = Enum.max(good, fn -> 0 end)

    again? =
      Enum.any?(
        Questions.all(run),
        &(&1.reason == "koba:limit" and &1.step == step and &1.answer == "Go on" and
            &1.line > since)
      )

    if again? do
      %{
        parts
        | "why_now" =>
            ~s(You already said "Go on", and this step failed again. ) <> parts["why_now"],
          "recommended" => %{
            "answer" => "Stop",
            "reason" =>
              "Another try probably gives the same result. To change it, write what the agent must " <>
                ~s(do in "Other answer".)
          }
      }
    else
      parts
    end
  end

  defp tried(parts, _kind, _run, _attempts), do: parts

  # The agent checked something that no test can prove. Koba asks this last, so one answer is enough.
  defp results_parts(run, last, step) do
    results = last.proof["results"]["criteria"]
    name = Koba.Work.StepsList.title(run, step)
    count = if length(results) == 1, do: "1 point", else: "#{length(results)} points"

    %{
      "question" => "The agent checked #{count} by hand. Do you accept what it saw?",
      "why_now" =>
        "No test in this repository can prove this, so only you can accept it. Everything else is " <>
          "ready for step #{step}, #{name}.",
      "facts" => [
        %{
          "text" => "All other conditions of Koba for this step are true.",
          "url" => "/tickets/#{run.repository}/#{run.number}"
        }
      ],
      "answers" => [
        %{
          "name" => "Accept",
          "result" =>
            "Koba goes on with step #{step}, #{name}. It asks again only when the files or the results change.",
          "can_undo" => false
        },
        %{
          "name" => "Check again",
          "result" => "The agent goes back to step 7, and checks these points again.",
          "can_undo" => true
        },
        @stop
      ],
      "recommended" => %{
        "answer" => "Accept",
        "reason" => "Read the results first. Another round cannot make a test for them."
      },
      "waits" => "Step #{step} and all steps after it.",
      "continues" => "Nothing. Koba waits for your answer.",
      "again" => 7,
      "results" => results
    }
  end

  # Only a change of the ticket can help now. No answer makes the scope smaller.
  defp scope_parts(run, attempts, step) do
    {_, _, items} = Scope.gaps(run, attempts)
    url = "/tickets/#{run.repository}/#{run.number}"
    count = if length(items) == 1, do: "1 criterion", else: "#{length(items)} criteria"
    says = if step == 2, do: "Triage", else: "The spec"

    %{
      "question" => "Can you correct the criteria of this ticket?",
      "why_now" =>
        "#{says} has no way to a proof for #{count}. Koba does all criteria of a ticket, so no file changes " <>
          "before this is clear.",
      "facts" => [%{"text" => "Each criterion and its reason is below.", "url" => url}],
      "answers" => [
        %{
          "name" => "Check again",
          "result" => "Koba reads the ticket again, and does step 2 again.",
          "can_undo" => true
        },
        @stop
      ],
      "recommended" => %{
        "answer" => "Check again",
        "reason" =>
          "Change the criteria in the ticket first, or tell the agent how to prove them."
      },
      "waits" => "Step #{step + 1} and all steps after it.",
      "continues" => "Nothing. Koba waits for your answer.",
      "again" => 2,
      "scope" => for(item <- items, do: Map.take(item, ~w(id text reason)))
    }
  end

  # A file that controls the checks or the agents is not in the plan. No step can permit it. "Accept all
  # recommendations" must not permit it either, so the yes is never the recommended answer. The facts decide
  # what Koba recommends, and without a fact against the change it recommends nothing.
  defp control_parts(run, attempts, step, text) do
    %{"control" => control, "commit" => commit} = List.last(attempts).proof
    files = control["files"] |> Map.keys() |> Enum.sort()
    explained = ControlFile.explain(control, attempts)
    without = explained["files"] |> Enum.map(& &1["without"]) |> Enum.uniq() |> Enum.join(" ")

    parts = %{
      "question" => "May this ticket change files that control the checks or the agents?",
      "why_now" => short("#{text}. Only you can permit this.", 300),
      "facts" => [
        %{
          "text" =>
            "The plan does not name these files, and nothing was pushed with this change.",
          "url" => "/tickets/#{run.repository}/#{run.number}"
        },
        %{
          "text" => short(explained["review"], 400),
          "url" => "/tickets/#{run.repository}/#{run.number}"
        }
      ],
      "answers" => [
        %{
          "name" => "Do it",
          "result" =>
            "Koba goes on with exactly this change of these files. Another change needs a new yes.",
          "can_undo" => false
        },
        %{
          "name" => "Take it out",
          "result" =>
            short(
              "Step 11 removes the change of these files, and then the run goes on. #{without} " <>
                "You can change this answer until step 11 has its commit.",
              400
            ),
          "can_undo" => true
        },
        @stop
      ],
      "waits" => "Step #{step} and all steps after it.",
      "continues" => "Nothing. Koba waits for your answer.",
      "again" => 11,
      "control" => %{
        "files" => files,
        "commit" => commit,
        "diff" => control["diff"],
        "cut" => control["cut"],
        "hidden" => control["hidden"],
        "reasons" => explained["reasons"],
        "explained" => explained["files"],
        "review" => explained["review"]
      }
    }

    # Without a recommendation, "Accept all recommendations" leaves this question open.
    if explained["recommended"],
      do: Map.put(parts, "recommended", explained["recommended"]),
      else: parts
  end

  # Only the owner can do this step, so it has no session and no tab.
  defp owner(run, attempts, step, instructions) do
    with {:ok, attempt} <- insert(run, attempts, step, "owner", state: "waits") do
      Questions.ask_koba(
        run,
        attempt,
        "owner",
        step,
        owner_parts(run, attempts, step, instructions)
      )

      text = Attempts.label(attempts ++ [attempt], attempt)

      run
      |> Work.update(state: "waits", step: step, step_text: text, message: nil)
      |> Notice.stopped(:question)
    else
      _ -> :ok
    end
  end

  defp owner_parts(run, attempts, step, instructions) do
    url = "/tickets/#{run.repository}/#{run.number}"

    {question, facts} =
      if step == 15 do
        # Only what the acceptance did not prove, or what is for the owner because of its risk.
        facts =
          for criterion <- Acceptance.for_owner(attempts),
              do: short("#{criterion["id"]}: #{criterion["text"]} #{criterion["why"]}", 400)

        {"Did your test of these points pass?", facts}
      else
        texts = for %{steps: %{^step => file}} <- files(run, instructions), do: file.text
        texts = if texts == [], do: [Steps.get(run.repository, step).instructions], else: texts
        {"Did the store or the other person approve this?", texts}
      end

    %{
      "question" => question,
      "why_now" => short("Only you can do this step. #{Enum.join(facts, " ")}", 300),
      "facts" => for(fact <- facts, do: %{"text" => fact, "url" => url}),
      "answers" => [
        %{"name" => "Yes", "result" => "Koba goes on with the next step.", "can_undo" => true},
        %{"name" => "No", "result" => "Koba goes back to step 7.", "can_undo" => true}
      ],
      "recommended" => %{"answer" => "Yes", "reason" => "All checks of Koba passed until now."},
      "waits" => "Each step after step #{step}.",
      "continues" => "Nothing. Koba waits for your answer."
    }
  end

  defp pad(step), do: step |> to_string() |> String.pad_leading(2, "0")

  defp short(text, size) do
    text = text |> String.replace(~r/\s+/, " ") |> String.trim()
    if String.length(text) > size, do: String.slice(text, 0, size - 3) <> "...", else: text
  end

  @doc """
  Saves the answer of the owner. Gives `:go` when the run goes on, or `:stop`. A question of Koba also
  accepts other words, and then the next sessions get them. For `by`, see `Questions.answered/2`.
  """
  def answer(question, answer, by \\ "answer") do
    run = Work.get(question.run_id)
    if run.engine == "flow", do: Engine.wake(run)
    Questions.answered([{question, answer}], by)

    cond do
      question.reason == "koba:unsure" ->
        sure(run, Repo.get(Attempt, question.attempt_id), answer)

      question.reason == "koba:owner" ->
        test(question, answer)
        :go

      not Evidence.koba?(question) ->
        :go

      answer == "Stop" ->
        :stop

      true ->
        if answer not in Koba.Work.Question.names(question), do: words(run, answer)
        :go
    end
  end

  defp test(question, answer) do
    attempt = Repo.get(Attempt, question.attempt_id)
    now = DateTime.utc_now(:second)

    changes =
      if answer == "Yes",
        do: [
          state: "done",
          message: "The owner said yes.",
          handoff: %{"result" => "done", "summary" => "The owner said yes."}
        ],
        else: [
          state: "returned",
          message: "The owner said no. #{answer}",
          proof: %{
            "missing" => [
              %{
                "name" => "owner",
                "step" => 7,
                "text" => "The test of the owner failed. #{answer}"
              }
            ]
          }
        ]

    Attempts.update(attempt, [finished_at: now] ++ changes)
  end

  @doc "The next sessions get these words of the owner."
  def words(run, text) do
    # After an error, the page gives the same words again.
    if String.contains?(run.prompt, text),
      do: run,
      else: Work.update(run, prompt: String.trim("#{run.prompt}\n\n#{text}"))
  end

  ## One attempt

  defp launch(run, attempts, attempt, how, prompt, instructions \\ nil) do
    if run.place == "headless" do
      with_attempt_lock(attempt, fn ->
        do_launch(run, attempts, attempt, how, prompt, instructions)
      end)
    else
      do_launch(run, attempts, attempt, how, prompt, instructions)
    end
  end

  # A server restart can leave its supervised task alive. The lock belongs to
  # that task and is released when it exits. It is only a local live-work guard.
  defp with_attempt_lock(attempt, work) do
    lock = {{__MODULE__, attempt.id}, self()}

    if :global.set_lock(lock, [node()], 0) do
      try do
        work.()
      after
        :global.del_lock(lock, [node()])
      end
    else
      :ok
    end
  end

  defp do_launch(run, attempts, attempt, how, prompt, instructions) do
    label = Attempts.label(attempts, attempt)
    attempt = Attempts.update(attempt, watched_at: nil, quiet: 0)

    run =
      Work.update(run,
        state: if(attempt.state == "starting", do: "starting", else: "working"),
        step: attempt.step,
        step_text: label,
        message: nil,
        block: if(run.rex_scope, do: run.block),
        events: [],
        left_open: if(attempt.step == 20, do: run.left_open)
      )

    result =
      with :ok <- RexScope.check(run),
           :ok <- Profiles.check(run, attempt, how),
           :ok <- Profiles.ready(run, attempt, prompt) do
        command(run, attempts, attempt, how, prompt, instructions)
      end

    case result do
      {:ok, command} when run.place == "rex" ->
        tab(run, attempt, rex_label(label, attempt), command)

      {:ok, command} when run.engine == "flow" ->
        detached(run, attempt, how, prompt, command)

      {:ok, command} ->
        headless(run, attempt, command)

      {:error, message} ->
        broken(run, attempt, message)

      :already_claimed ->
        :ok
    end
  end

  # Nothing started, so a second try or a correction by Claude would not help.
  defp broken(run, attempt, message) do
    Attempts.update(attempt, Outcome.failed(message))
    stop(run, "failed", message)
  end

  defp command(run, attempts, %{kind: "program"} = attempt, _how, _prompt, instructions) do
    before = Enum.reject(attempts, &(&1.id == attempt.id))

    with {:ok, folder} <- Work.folder(run.repository),
         {:ok, instructions} <-
           if(instructions, do: {:ok, instructions}, else: Instructions.read(run.repository)) do
      instructions = Koba.Work.StepsList.into(instructions, run)
      branch = Workspace.default_branch(run.repository, folder)
      {run, problem} = if attempt.step == 20, do: Scope.finish(run, before), else: {run, nil}
      input = Evidence.input(run, attempt.step, before, branch, Work.acting(instructions))
      input = if problem, do: Map.put(input, :read_problem, problem), else: input
      programs = programs(run, attempt.step, instructions)

      # Step 9 runs its independent checks as a workflow first (#140). The program gets the results.
      # With the setting, the checks run in the machine of the ticket (#118), and not on this computer.
      input =
        case Koba.Sandbox.TicketMachine.checks(run, attempt, programs, input) do
          {:machine, input} -> input
          :host -> Koba.Workflow.Checks.before(run, attempt, programs, input)
        end

      command = Work.program_command(run, attempt, branch, input, programs)

      descriptor =
        program_descriptor(run, attempt, branch, instructions, programs, command, input)

      with :ok <- RexScope.permit_program(run, attempt.step, programs) do
        case claim_program(attempt, descriptor) do
          :ok -> {:ok, command}
          :claimed -> :already_claimed
        end
      end
    end
  end

  defp command(run, _attempts, attempt, how, prompt, instructions),
    do: Work.step_command(run, attempt, how, prompt, instructions: instructions)

  # The checkpoint describes the command before it can have an effect. A changed
  # instruction cannot turn an unknown old effect into a safe new read.
  defp program_descriptor(run, attempt, branch, instructions, programs, command, input) do
    implementation =
      case command do
        [_, _, script | _] when is_binary(script) ->
          :crypto.hash(:sha256, script) |> Base.encode16(case: :lower)

        _ ->
          nil
      end

    %{
      "operation_id" => attempt.id,
      "state" => "claimed",
      "effect" => if(programs == [{".", "koba:report"}], do: "read", else: "unknown"),
      "programs" =>
        Enum.map(programs, fn {part, program} -> %{"part" => part, "command" => program} end),
      "acting" => Work.acting(instructions),
      "source" => %{
        "repository" => run.repository,
        "branch" => run.branch,
        "clone" => run.clone,
        "folder" => run.folder,
        "server" => run.server,
        "revision" => commit(run),
        "default_branch" => branch
      },
      "implementation" => implementation,
      "input" =>
        :crypto.hash(:sha256, :erlang.term_to_binary(input, [:deterministic]))
        |> Base.encode16(case: :lower)
    }
  end

  defp claim_program(attempt, descriptor) do
    current = Repo.get!(Attempt, attempt.id)
    proof = current.proof || %{}

    if proof["program_launch"] do
      :claimed
    else
      query =
        from(a in Attempt,
          join: r in Run,
          on: r.id == a.run_id,
          where: a.id == ^attempt.id and is_nil(a.finished_at) and is_nil(r.finished_at),
          where: a.state in ["starting", "working"]
        )

      query =
        if is_nil(current.proof),
          do: from(a in query, where: is_nil(a.proof)),
          else: from(a in query, where: a.proof == ^current.proof)

      {count, _} =
        Repo.update_all(query, set: [proof: Map.put(proof, "program_launch", descriptor)])

      if count == 1, do: :ok, else: :claimed
    end
  end

  defp recover_program(run, attempts, attempt) do
    with_attempt_lock(attempt, fn -> recover_program_locked(run, attempts, attempt) end)
  end

  defp recover_program_locked(run, attempts, attempt, interruption \\ nil) do
    descriptor = (attempt.proof || %{})["program_launch"]

    case reconcile_push(run, attempt, descriptor) do
      :observed ->
        next(run)

      :stale ->
        :ok

      :unknown ->
        cond do
          descriptor["effect"] == "read" ->
            recover_read(run, attempts, attempt, descriptor)

          interruption ->
            hold_program(run, attempt, "#{interruption} The program result is unknown.")

          asks?(run, attempt) ->
            :ok

          true ->
            unsure(run, attempt)
        end
    end
  end

  # Read the original gate and the exact destination. Neither an absent ref nor
  # a failed read proves that an earlier push cannot still finish.
  defp reconcile_push(%{server: nil} = run, attempt, %{
         "operation_id" => id,
         "programs" => [%{"part" => ".", "command" => "koba:push-main"}],
         "source" => %{"revision" => revision, "default_branch" => branch}
       })
       when id == attempt.id and is_binary(revision) and is_binary(branch) do
    path = ".koba/runs/#{run.id}/#{attempt.id}/proof.json"
    ref = "refs/heads/#{branch}"

    with true <- revision =~ ~r/\A[0-9a-f]{40,64}\z/,
         {:ok, text} <- Work.file(run, path),
         {:ok,
          %{
            "action" => "koba:push-main",
            "commit" => ^revision,
            "result" => result,
            "missing" => []
          } = gate}
         when result in ["started", "done"] <- Jason.decode(text),
         {output, 0} <-
           Command.run(
             [
               "git",
               "-C",
               Path.join(run.clone, run.folder),
               "ls-remote",
               "--heads",
               "--",
               "origin",
               ref
             ],
             timeout: 30,
             env:
               Work.environment() ++
                 [{"GIT_TERMINAL_PROMPT", "0"}, {"SSH_ASKPASS_REQUIRE", "never"}]
           ),
         true <- String.trim(output) == revision <> "\t" <> ref do
      summary = "Koba observed the original commit on the destination."

      proof =
        gate
        |> Map.put("result", "observed")
        |> Map.put("reconciled", true)
        |> Map.put("program_launch", attempt.proof["program_launch"])

      handoff = %{"result" => "done", "summary" => summary, "commit" => revision}

      {:ok, result} =
        Repo.transaction(fn ->
          current_run = lock(run.id)
          current = Repo.get(Attempt, attempt.id)

          if current_run && is_nil(current_run.finished_at) && current &&
               Attempts.open?(current) && current.proof == attempt.proof do
            Attempts.update(current,
              state: "done",
              message: summary,
              handoff: handoff,
              proof: proof,
              finished_at: DateTime.utc_now(:second)
            )

            :observed
          else
            :stale
          end
        end)

      result
    else
      _ -> :unknown
    end
  end

  defp reconcile_push(_, _, _), do: :unknown

  defp recover_read(run, attempts, attempt, descriptor) do
    with %{"effect" => "read", "source" => %{"revision" => revision}} when is_binary(revision) <-
           descriptor,
         true <- run.place == "headless" and is_nil(attempt.proof["read_retry"]),
         :ok <- Profiles.check(run, attempt, "start"),
         {:ok, folder} <- Work.folder(run.repository),
         {:ok, instructions} <- Instructions.read(run.repository),
         instructions = Koba.Work.StepsList.into(instructions, run),
         branch = Workspace.default_branch(run.repository, folder),
         programs = programs(run, attempt.step, instructions),
         before = Enum.reject(attempts, &(&1.id == attempt.id)),
         input = Evidence.input(run, attempt.step, before, branch, Work.acting(instructions)),
         command = Work.program_command(run, attempt, branch, input, programs),
         ^descriptor <-
           program_descriptor(run, attempt, branch, instructions, programs, command, input),
         {:ok, attempt} <- claim_read_retry(attempt) do
      # A proven read has no external effect. Run the exact pinned implementation.
      if run.engine == "flow",
        do: detached(run, attempt, "start", "", command),
        else: headless(run, attempt, command)
    else
      {:error, :stale} ->
        :ok

      _ ->
        hold_program(
          run,
          attempt,
          "Koba cannot repeat this read. Its inputs changed or its retry was used."
        )
    end
  end

  # Save the one retry before the program can start. A restart cannot restore the budget.
  defp claim_read_retry(attempt) do
    proof = Map.put(attempt.proof, "read_retry", 1)

    query =
      from(a in Attempt,
        join: r in Run,
        on: r.id == a.run_id,
        where: a.id == ^attempt.id and is_nil(a.finished_at) and is_nil(r.finished_at),
        where: a.proof == ^attempt.proof and a.state in ["working", "starting"]
      )

    case Repo.update_all(query, set: [proof: proof, quiet: 0, watched_at: nil]) do
      {1, _} -> {:ok, Repo.get!(Attempt, attempt.id)}
      _ -> {:error, :stale}
    end
  end

  # The first step can end before Rex gives the ID of its tab. So nobody reads the attempt before its
  # tab is in the database, and this looks at it directly after that.
  defp tab(run, attempt, label, command) do
    command = Koba.Work.Environment.wrap(run, command)
    old = old_tab(run, attempt)

    result =
      if old,
        do: again_in_tab(run, attempt, old, label, command),
        else: Rex.tab(run, Work.label(run), label, command)

    case result do
      {:ok, session, window, block} ->
        opened(run, attempt, session, window, block)

      {:error, message} ->
        broken(run, attempt, message)

      {:unknown, message} ->
        recovery_wait(
          run,
          "Rex did not confirm the tab. Inspect Rex before you start again. #{message}"
        )
    end
  end

  # The tab of this step, when Koba saved it and its program ended. A tab that the owner closed, or one
  # whose program still works, is not for a new program (#72).
  defp old_tab(%{session: "" <> _} = run, attempt) do
    old = run |> Attempts.list() |> Attempts.tab(attempt.step)
    if old && Rex.state(%{run | block: old.block}) == :ended, do: old
  end

  defp old_tab(_run, _attempt), do: nil

  # The text of the old try goes into its folder first, because the new program takes its place.
  defp again_in_tab(run, attempt, old, label, command) do
    with {:ok, text} <- Rex.text(run, old.block), do: keep_text(run, old, text)

    case Rex.reuse(run, old.window, old.block, label, command) do
      {:ok, _session, _window, _block} = result ->
        if old.id != attempt.id,
          do:
            Repo.update_all(from(a in Attempt, where: a.id == ^old.id),
              set: [window: nil, block: nil]
            )

        result

      # Nothing started in the old tab, so the step gets a new one.
      {:error, _message} ->
        Rex.tab(run, Work.label(run), label, command)

      unknown ->
        unknown
    end
  end

  defp keep_text(%{server: nil} = run, old, text) do
    folder = Path.join([Work.home(), ".koba/runs", run.id, old.id])
    stamp = DateTime.utc_now() |> DateTime.to_unix()
    with :ok <- File.mkdir_p(folder), do: File.write(Path.join(folder, "tab-#{stamp}.txt"), text)
  end

  defp keep_text(run, old, text),
    do: Rex.write(run.server, ".koba/runs/#{run.id}/#{old.id}/tab.txt", text)

  # The program `tab` of an agent opens its tabs in the session of the ticket. See `priv/work/tab.pl`.
  defp note_session(%{server: nil} = run, session) do
    folder = Path.join([Work.home(), ".koba/runs", run.id])
    with :ok <- File.mkdir_p(folder), do: File.write(Path.join(folder, "session"), session)
  end

  defp note_session(run, session) do
    if run.session != session,
      do: Rex.write(run.server, ".koba/runs/#{run.id}/session", session)
  end

  defp opened(run, attempt, session, window, block, found? \\ false) do
    note_session(run, session)
    # In an outage this waits, because Koba would not know the tab.
    opened =
      Database.wait(fn ->
        attempt = Attempts.update(Repo.get(Attempt, attempt.id), window: window, block: block)
        finished_at = Work.get(run.id).finished_at

        # The owner can stop the run, or send it to another step, in this time.
        if finished_at || !Attempts.open?(attempt) do
          if Attempts.open?(attempt),
            do: Attempts.update(attempt, state: "stopped", finished_at: finished_at)

          nil
        else
          Work.update(
            run,
            found(run, attempt) ++ RexScope.location(run, session, window, block, attempt.id)
          )
        end
      end)

    cond do
      opened -> see(opened, false)
      # Only the reply to a launch proves that Koba opened this pane. A search by name does not.
      found? -> :ok
      true -> Rex.close(%{run | session: session, block: block})
    end

    :ok
  end

  defp headless(run, attempt, command) do
    work = fn ->
      # The time in the queue of the agents is not work.
      Attempts.update(attempt, watched_at: DateTime.utc_now(:second))
      if attempt.kind != "program", do: Work.update(run, state: "working")

      Command.run(Koba.Work.Environment.wrap(run, command),
        timeout: whole(attempt) + 60,
        env: Work.environment()
      )
    end

    # A program can wait for a person, so it takes no place from the agents.
    result = if attempt.kind == "program", do: work.(), else: Lanes.run("agents", work)
    ended(run, attempt, result, false)
  end

  # The program of a headless attempt ended.
  defp ended(run, attempt, {output, status}, remind?) do
    # In an outage this waits, because only this process knows how the program ended.
    {attempt, now} = Database.wait(fn -> read(run, attempt) end)
    attempts = Database.wait(fn -> Attempts.list(run) end)

    cond do
      attempt.finished_at ->
        next(run)

      now == :remind or remind? ->
        launch(Work.get(run.id), attempts, attempt, "resume", @remind)

      attempt.resume_at ->
        rest(run, attempts, attempt)

      # The program still waits for a person.
      attempt.state == "waits" and attempt.kind == "program" ->
        recover_program(Work.get(run.id), attempts, attempt)

      attempt.state == "waits" ->
        launch(Work.get(run.id), attempts, attempt, "start", "")

      status == 124 and attempt.kind == "program" ->
        recover_program_locked(run, attempts, attempt, "The program timed out.")

      status == 124 ->
        fail(run, attempt, too_long(whole(attempt)), true)

      true ->
        fail(run, attempt, last_words(output))
    end
  end

  # The program goes on when Koba ends, and `work/1` finds it again.
  defp detached(run, attempt, how, prompt, command) do
    word = if prompt == @remind, do: "remind", else: how

    work = fn ->
      Attempts.update(attempt, watched_at: DateTime.utc_now(:second))
      if attempt.kind != "program", do: Work.update(run, state: "working")

      Detached.run(
        run,
        attempt,
        word,
        Koba.Work.Environment.wrap(run, command),
        whole(attempt) + 60
      )
    end

    result = if attempt.kind == "program", do: work.(), else: Lanes.run("agents", work)
    settle(run, attempt, result)
  end

  defp settle(run, attempt, :lost), do: lost(run, attempt)

  # Koba can stop after the note that a handoff is missing, and before it asks for it.
  defp settle(run, attempt, result) do
    attempt = Database.wait(fn -> Repo.get(Attempt, attempt.id) end)
    remind? = attempt.reminded and not Detached.started?(run, attempt, "remind")
    ended(run, attempt, result, remind?)
  end

  # Claude has a limit now. The clock of the computer also goes on when it sleeps. The owner can stop the
  # step in this time, and another process can get a new time from Claude, so this reads the attempt again.
  defp rest(run, attempts, attempt) do
    now = Database.wait(fn -> Repo.get(Attempt, attempt.id) end)
    attempt = %{now | resume_at: now.resume_at || attempt.resume_at}
    left = DateTime.diff(attempt.resume_at, DateTime.utc_now())

    cond do
      not Attempts.open?(attempt) ->
        :ok

      left > 0 ->
        receive do: (:never -> :ok), after: (:timer.seconds(min(left, 5)) -> :ok)
        rest(run, attempts, attempt)

      true ->
        attempt = Attempts.update(attempt, state: "working", resume_at: nil)
        launch(Work.get(run.id), attempts, attempt, "resume", @go_on)
    end
  end

  defp last_words(output) do
    String.trim(String.slice(output, -500, 500) || output)
  end

  # The step failed, and `Next` says if Koba tries it again.
  defp fail(run, attempt, message, stuck? \\ false) do
    changes = Outcome.failed(message)
    proof = Map.put(attempt.proof || %{}, "stuck", true)
    Attempts.update(attempt, if(stuck?, do: Map.put(changes, :proof, proof), else: changes))
    next(run)
  end

  ## The watch

  # Counts the time of the open attempt, and says why Koba must end it, or nil. A look can come late,
  # because Koba was off or the computer was asleep, so one look counts at most a minute.
  defp watch(attempt, events) do
    now = DateTime.utc_now(:second)
    seconds = if attempt.watched_at, do: DateTime.diff(now, attempt.watched_at), else: 0
    seconds = seconds |> max(0) |> min(60)
    waits? = Events.waits_since(events) != nil
    quiet = if length(events) == attempt.watched, do: attempt.quiet + seconds, else: 0
    worked = if waits?, do: attempt.worked, else: attempt.worked + seconds
    looked = [watched_at: now, watched: length(events), quiet: quiet, worked: worked]
    # Another process can end the attempt now, and only these fields are of the watch.
    Repo.update_all(from(a in Attempt, where: a.id == ^attempt.id), set: looked)

    program? = attempt.kind == "program"
    tool = max(attempt.limit || 0, limits().tool)

    cond do
      worked >= whole(attempt) -> too_long(whole(attempt))
      program? and quiet >= tool -> "The program did not end in #{time(tool)}."
      program? -> nil
      quiet >= tool -> "One command did not end in #{time(tool)}."
      quiet < limits().silent or Events.busy?(events) -> nil
      true -> "Claude said nothing for #{time(limits().silent)}."
    end
  end

  defp events(run, attempt) do
    case Work.file(run, path(run, attempt)) do
      {:ok, text} -> Events.all(text)
      _ -> []
    end
  end

  defp whole(attempt), do: max(attempt.limit || 0, limits().attempt)
  defp too_long(seconds), do: "The step worked for #{time(seconds)}."

  defp time(seconds) when seconds >= 7200 and rem(seconds, 3600) == 0,
    do: "#{div(seconds, 3600)} hours"

  defp time(seconds) when seconds >= 120, do: "#{div(seconds, 60)} minutes"
  defp time(seconds), do: "#{seconds} seconds"

  # First the state, because the end of the program also writes lines. The next step starts only when
  # the old program ended, because both use the same worktree.
  defp stuck(run, %{kind: "program"} = attempt, reason) do
    # A timed-out action can already have changed its destination. Ending the
    # process does not prove that the effect failed or permit a second start.
    result = Rex.finish(run)
    message = "#{reason} The program result is unknown."

    message =
      if match?({:error, _}, result),
        do: message <> " Rex could not confirm its stop.",
        else: message

    hold_program(run, attempt, message)
  end

  defp stuck(run, attempt, reason) do
    message = "#{reason} Koba ended it."
    proof = Map.put(attempt.proof || %{}, "stuck", true)
    Attempts.update(attempt, Map.put(Outcome.failed(message), :proof, proof))

    case Rex.finish(run) do
      :ok ->
        next(run)

      {:error, error} ->
        text = "#{reason} Koba could not end its program. Close its tab, and then go on. #{error}"
        stop(run, "failed", text)
    end
  end

  defp hold_program(run, attempt, message) do
    proof = Map.put(attempt.proof || %{}, "recovery_hold", true)
    Attempts.update(attempt, state: "waits", message: message, watched_at: nil, proof: proof)
    Work.update(run, state: "waits", message: message)
    :ok
  end

  @doc "A headless attempt did not end, and its process is gone. Its program needs 2 seconds to end."
  def ended(run, id, reason) do
    attempt = Repo.get(Attempt, id)
    stopped = if run.engine == "flow", do: Detached.stop(run, attempt), else: Process.sleep(2_500)
    attempt = Repo.get(Attempt, id)

    cond do
      not Attempts.open?(attempt) ->
        :ok

      attempt.kind != "program" ->
        fail(run, attempt, "#{reason} Koba ended it.", true)

      stopped != :ok ->
        hold_program(run, attempt, "#{reason} Koba could not confirm the stop.")

      true ->
        with_attempt_lock(attempt, fn ->
          recover_program_locked(run, Attempts.list(run), attempt, reason)
        end)
    end

    if run.engine == "flow" and Repo.get!(Attempt, id).finished_at != nil,
      do: Engine.go(run),
      else: :ok
  end

  # Another person must act, and nothing is wrong. The owner gets one notification.
  defp person(run, attempt, events) do
    since = Events.waits_since(events)

    if since && not attempt.told && System.os_time(:second) - since >= limits().person do
      attempt = Attempts.update(attempt, told: true)
      Work.update(Work.get(run.id), message: waits(attempt))
      text = "Step #{attempt.step} waits for another person for #{time(limits().person)}."
      Notice.show(run, text)
    end
  end

  defp waits(%{told: true} = attempt),
    do: "#{attempt.message} This waits for more than #{time(limits().person)}."

  defp waits(attempt), do: attempt.message

  ## What an attempt says

  @doc """
  Reads the new lines of the open attempt. On Rex, this also starts what comes next. `check?` also
  asks Rex if the tab still works.
  """
  def look(%{engine: "flow"} = run, check?) do
    see(run, check?)
    Engine.looked(run)
  end

  def look(run, check?), do: see(run, check?)

  defp see(run, check?) do
    run = Work.get(run.id)
    attempt = run.finished_at == nil && run |> Attempts.list() |> Attempts.open()

    cond do
      run.finished_at -> :ok
      # Nothing of a paused run works. A program that pushes or deploys goes on to its end.
      run.pause != nil and Koba.Work.Pause.holds?(run, attempt || nil) -> :ok
      # The server starts it when there is a place.
      !attempt and run.queued_at != nil -> :ok
      # Koba stopped between two steps, or another process starts the next one now.
      !attempt -> if run.place == "rex" and run.state != "waits", do: next(run), else: :ok
      attempt.kind == "owner" -> :ok
      attempt.state == "waits" and (attempt.proof || %{})["recovery_hold"] == true -> :ok
      run.place == "headless" -> show(run, attempt, check?)
      error = scope_error(run, attempt) -> recovery_wait(run, attempt, error)
      # The checks of step 9 work before the tab opens (#140), so no tab is missing.
      Koba.Workflow.Checks.busy?(attempt) -> :ok
      attempt.block == nil -> if check?, do: find(run, Attempts.list(run), attempt), else: :ok
      true -> follow(run, attempt, check?)
    end
  end

  defp follow(run, attempt, check?) do
    # The attempt owns the block. The run can still name an older block.
    run = %{run | block: attempt.block}
    {attempt, now} = read(run, attempt)

    cond do
      attempt.finished_at ->
        if attempt.state == "failed", do: clear(run, attempt)
        next(run)

      now == :remind ->
        with {:error, message} <- Rex.send_text(run, @remind) do
          # When Rex does not answer at all, the next look finds the missing handoff again.
          if Rex.state(run) == :unknown,
            do: Attempts.update(attempt, reminded: false, seen: 0),
            else: fail(run, attempt, message)
        end

      check? ->
        check(run, attempt)

      true ->
        :ok
    end
  end

  # A start that failed leaves no empty tab. The text of its error is on the page. The other tabs stay.
  defp clear(run, attempt) do
    with {:ok, text} <- Work.file(run, path(run, attempt)), true <- Events.never_began?(text) do
      tab = from(a in Attempt, where: a.id == ^attempt.id and not is_nil(a.block))

      # Two processes can see the same end, and only the first one closes the tab.
      if match?({1, _}, Repo.update_all(tab, set: [window: nil, block: nil])) do
        Rex.close(%{run | block: attempt.block})
        Work.update(Work.get(run.id), block: nil)
      end
    end
  end

  defp check(run, attempt) do
    state = Rex.state(run)
    attempt = answered(run, attempt, state)

    case state do
      :gone ->
        # A closed tab is a decision of the owner, and not an error of the step.
        Attempts.update(attempt, state: "stopped", finished_at: DateTime.utc_now(:second))
        text = "The tab of step #{attempt.step} is closed. Send a message to go on."
        stop(run, "ended", text)

      :ended ->
        # Its last line can come between the read and this question.
        {attempt, _} = read(run, attempt)

        if attempt.finished_at,
          do: next(run),
          else: fail(run, attempt, "The program of the tab ended without a result.")

      _ ->
        cond do
          state != :yes ->
            :ok

          attempt.resume_at ->
            turn(run, attempt)

          true ->
            events = events(run, attempt)

            if reason = watch(attempt, events),
              do: stuck(run, attempt, reason),
              else: person(run, attempt, events)
        end

        :ok
    end
  end

  # Koba does not know if the program works, so it only waits, and the watch counts nothing.
  defp answered(run, attempt, :unknown) do
    attempt =
      if attempt.unanswered_at,
        do: attempt,
        else: Attempts.update(attempt, unanswered_at: DateTime.utc_now(:second))

    late(run, attempt, silent(run, attempt))
    # The page also needs the time that goes by.
    Work.broadcast()
    attempt
  end

  defp answered(_run, %{unanswered_at: nil} = attempt, _state), do: attempt

  defp answered(run, attempt, _state) do
    attempt = Attempts.update(attempt, unanswered_at: nil)
    now = Work.get(run.id)

    # The question about the wait is not necessary now. Another question of the run stays.
    if now.finished_at == nil and now.state == "asks" and
         now.message in [silent(run, attempt), RexScope.error()],
       do: Work.update(now, state: started(attempt), message: nil)

    Work.broadcast()
    attempt
  end

  defp started(%{state: "starting"}), do: "starting"
  defp started(_attempt), do: "working"

  defp silent(run, attempt) do
    place = if run.server, do: "Rex on #{run.server}", else: "Rex on this computer"

    "#{place} does not say if the program of step #{attempt.step} works. Look at it, and then go on or stop."
  end

  # The wait for an answer is longer than its limit, so the owner must know it. The attempt stays open, and
  # the next look goes on when the answer comes.
  defp late(run, attempt, message) do
    now = unanswered?(attempt) && Work.get(run.id)

    if now && now.finished_at == nil && now.state != "asks" do
      Work.update(now, state: "asks", message: message)
      Work.broadcast()
    end

    :ok
  end

  @doc "If Rex does not answer for so long that the owner must know it."
  def unanswered?(%{unanswered_at: nil}), do: false

  def unanswered?(attempt),
    do: DateTime.diff(DateTime.utc_now(), attempt.unanswered_at) >= limits().rex

  # Claude had a limit, and it is over now. `claude.pl` waits for this text in the tab.
  defp turn(run, attempt) do
    if DateTime.compare(DateTime.utc_now(), attempt.resume_at) != :lt do
      case Profiles.check(run, attempt, "resume") do
        :ok ->
          with :ok <- Rex.send_text(run, @go_on) do
            Attempts.update(attempt, state: "working", resume_at: nil, watched_at: nil, quiet: 0)
            Work.update(run, message: nil)
          end

        {:error, message} ->
          Work.update(run, state: "waits", message: message)
      end
    end
  end

  # The process that waits for the program reads its end. This is for the page and for the watch.
  defp show(run, attempt, check?) do
    if check? and attempt.watched_at != nil and attempt.resume_at == nil do
      events = events(run, attempt)

      if reason = watch(attempt, events),
        do: Server.stuck(run, attempt, reason),
        else: person(run, attempt, events)
    end

    with {:ok, text} <- Work.file(run, path(run, attempt)),
         {changes, _now} <- Outcome.read(text, %{attempt | seen: 0}),
         {:ok, true} <-
           Repo.transaction(fn -> shown(run.id, attempt, changes, Events.prompted?(text)) end) do
      Work.broadcast()
    end

    :ok
  end

  # The end of the program can come after the read of this text. Then its message is newer.
  defp shown(id, attempt, changes, prompted?) do
    run = lock(id)

    if run && Repo.get(Attempt, attempt.id).seen == attempt.seen && changes.events != run.events do
      waits = if changes[:state] == "waits", do: waits(Map.merge(attempt, changes))
      Work.save(run, events: changes.events, message: waits)
      if changes[:model], do: Attempts.update(attempt, model: changes.model)
      if prompted?, do: Messages.got(run, attempt.prompt)
      true
    end
  end

  # Gives the attempt as it is now, and what is necessary. Two reads can have the same lines, so the
  # second one waits, and then finds nothing new.
  defp read(run, attempt) do
    with {:ok, text} <- Work.file(run, path(run, attempt)),
         {:ok, {%Attempt{} = attempt, now, slow}} <-
           Repo.transaction(fn -> save(run.id, attempt.id, text) end) do
      # The tokens and the limit of the subscription. A limit can give the step to another profile.
      attempt = Koba.Work.Subscriptions.seen(run, attempt, text)

      # The proof that the agent has a message of the owner, and that it answered (#157).
      if text =~ ~s("event":"typed") or text =~ ~s("event":"got"),
        do: Koba.Work.Messages.proof(run, attempt, text)

      if attempt.step == 9 and attempt.kind == "program" and attempt.finished_at != nil,
        do: Koba.Workflow.record_checks(run, attempt)

      # A walkthrough that names something that is not in the code stops the step (#45).
      attempt =
        case attempt.finished_at && Koba.Walkthrough.Step.after_step(run, attempt) do
          {:failed, failed} -> failed
          _ -> attempt
        end

      Work.broadcast()
      for text <- slow, do: Notice.show(run, "Step #{attempt.step}: #{text}", "slow")
      # After the transaction, because this can start a program.
      if attempt.state == "stopped", do: Notice.stopped(Work.get(run.id), :failed)
      {attempt, now}
    else
      _ -> {Repo.get(Attempt, attempt.id), nil}
    end
  end

  defp save(run_id, id, text) do
    run = lock(run_id)
    attempt = Repo.get(Attempt, id)

    with %Run{} <- run,
         true <- Attempts.open?(attempt),
         {changes, now} <- Outcome.read(text, attempt) do
      cost = (changes[:cost] || attempt.cost) - attempt.cost
      slow = Events.slow(text, attempt.seen)

      changes =
        if changes[:proof] && attempt.proof && attempt.proof["program_launch"],
          do:
            Map.update!(
              changes,
              :proof,
              &Map.merge(&1, Map.take(attempt.proof, ~w(program_launch read_retry)))
            ),
          else: changes

      attempt = Attempts.update(attempt, changes)
      if attempt.finished_at && attempt.handoff, do: keep(run, attempt)
      if Events.prompted?(text), do: Messages.got(run, attempt.prompt)
      if Events.never_began?(text), do: Messages.lost(run, attempt.message)

      with %{"gone" => [_ | _] = commits} when attempt.finished_at != nil <- attempt.proof,
           do: Questions.close_gone(run, commits)

      Work.save(run,
        # `waits` of an attempt is for another person, and not for the owner.
        state:
          cond do
            attempt.state == "stopped" -> "failed"
            attempt.state == "starting" -> "starting"
            true -> "working"
          end,
        events: attempt.events,
        cost: run.cost + cost,
        # Only the owner can correct the reason, for example a sign-in that ended.
        finished_at: if(attempt.state == "stopped", do: attempt.finished_at),
        message: if(attempt.state in ~w(waits stopped), do: waits(attempt))
      )

      {attempt, now, slow}
    end
  end

  defp keep(run, attempt) do
    for decision <- attempt.handoff["decisions"] || [] do
      Repo.insert!(%Decision{
        run_id: run.id,
        attempt_id: attempt.id,
        workspace_id: run.workspace_id,
        text: decision["text"],
        reason: decision["reason"],
        options: decision["options"] || [],
        evidence: decision["evidence"] || []
      })
    end

    Koba.Memory.keep(run, attempt)
    Questions.ask(run, attempt, attempt.handoff["questions"] || [])
  end

  defp path(run, attempt), do: ".koba/runs/#{run.id}/#{attempt.id}/events.jsonl"

  ## A stop, and a new start of Koba

  defp stop(run, state, message) do
    run =
      Work.update(run, state: state, message: message, finished_at: DateTime.utc_now(:second))

    # The owner closed the tab, and knows it.
    if state == "failed", do: Notice.stopped(run, :failed), else: :ok
  end

  @doc "Ends the program of the open attempt. The tabs of the other steps stay."
  def halt(run) do
    attempt = run |> Attempts.list() |> Attempts.open()

    result =
      cond do
        (run.place == "rex" and attempt) && attempt.block ->
          with :ok <- RexScope.check(run, attempt),
               do: Rex.close(%{run | block: attempt.block})

        attempt && detached?(run) ->
          Detached.stop(run, attempt)

        true ->
          :ok
      end

    gone? = match?({:error, _}, result) and elem(result, 1) =~ "not found"

    if result == :ok or gone? do
      now = DateTime.utc_now(:second)
      if attempt, do: Attempts.update(attempt, state: "stopped", finished_at: now)
      :ok
    else
      result
    end
  end

  defp detached?(run), do: run.engine == "flow" and run.place == "headless"

  @doc """
  Goes on after an outage of the database ended the process of a step. `step` is the one that the owner
  selected, and `since` is the start of that process. When the step did not start, it starts now.
  """
  def after_outage(run, step, since) do
    started? = Enum.any?(Attempts.list(run), &(DateTime.compare(&1.started_at, since) != :lt))
    if step && !started?, do: go(run, step: step), else: resume(run)
  end

  @doc """
  Goes on after a new start of Koba. A headless program ended with Koba, so its attempt starts again:
  a session continues its conversation, and an action first looks if it is already done.
  """
  # A paused run stays paused after a new start of Koba.
  def resume(%{pause: "" <> _}), do: :ok

  def resume(%{engine: "flow"} = run) do
    case RexScope.check(run) do
      :ok -> Engine.resume(run)
      {:error, message} -> recovery_wait(run, message)
    end
  end

  def resume(run) do
    run = Work.get(run.id)
    attempts = Attempts.list(run)
    attempt = Attempts.open(attempts)

    cond do
      run.finished_at -> :ok
      run.pause != nil -> :ok
      attempt == nil and run.queued_at != nil -> :ok
      attempt == nil -> if run.state != "waits", do: next(run), else: :ok
      attempt.kind == "owner" -> :ok
      error = scope_error(run, attempt) -> recovery_wait(run, error)
      run.place == "rex" and attempt.block != nil -> verify_resume(run, attempt)
      run.place == "rex" -> find(run, attempts, attempt)
      true -> again(run, attempts, attempt)
    end
  end

  @doc """
  Does the open attempt of a durable run to its end, or goes on with it after a new start of Koba. On
  Rex, it only opens the tab.
  """
  def work(run) do
    attempts = Attempts.list(run)
    attempt = Attempts.open(attempts)

    cond do
      run.finished_at != nil or attempt == nil or attempt.kind == "owner" ->
        :ok

      run.pause != nil or attempt.state == "paused" ->
        :ok

      error = scope_error(run, attempt) ->
        recovery_wait(run, error)

      run.place == "rex" and attempt.block != nil ->
        verify_resume(run, attempt)

      run.place == "rex" and attempt.proof == %{"rex_launch" => "pending"} ->
        initial_rex(run, attempts, attempt, nil)

      run.place == "rex" ->
        find(run, attempts, attempt)

      asks?(run, attempt) ->
        :ok

      folder = Detached.last(run, attempt) ->
        attach(run, attempt, folder)

      attempt.resume_at ->
        rest(run, attempts, attempt)

      attempt.kind == "program" and (attempt.proof || %{})["program_launch"] != nil ->
        recover_program(run, attempts, attempt)

      true ->
        launch(run, attempts, attempt, "start", attempt.prompt)
    end
  end

  # The program of another Koba can still work. It has a place of the agents, as each session.
  defp attach(run, attempt, folder) do
    wait = fn -> Detached.attach(folder, whole(attempt) + 60) end

    settle(
      run,
      attempt,
      if(attempt.kind == "program", do: wait.(), else: Lanes.hold("agents", wait))
    )
  end

  # The computer stopped, and the program ended without a status. An action of Koba first looks if it is
  # already done. Koba cannot look for a program of the repository, so only the owner knows it.
  defp lost(run, attempt) do
    {attempt, _} = Database.wait(fn -> read(run, attempt) end)
    attempts = Attempts.list(run)

    cond do
      attempt.finished_at -> next(run)
      attempt.kind == "program" -> recover_program(run, attempts, attempt)
      attempt.resume_at -> rest(run, attempts, attempt)
      Work.talked?(attempt) -> launch(run, attempts, attempt, "resume", @again)
      true -> launch(run, attempts, attempt, "start", attempt.prompt)
    end
  end

  defp asks?(run, attempt),
    do:
      Enum.any?(
        Questions.open(run),
        &(&1.attempt_id == attempt.id and &1.reason == "koba:unsure")
      )

  defp unsure(run, attempt) do
    text = "The computer stopped while the program of step #{attempt.step} worked."

    Questions.ask_koba(run, attempt, "unsure", attempt.step, %{
      "question" => "Did the program of step #{attempt.step} do its work?",
      "why_now" =>
        "#{text} Koba does not know if the action is done, and a second start can do it again.",
      "facts" => [
        %{
          "text" => "Look at the real system, for example at the release or at the server.",
          "url" => "/tickets/#{run.repository}/#{run.number}"
        }
      ],
      "answers" => [
        %{
          "name" => "It is done",
          "result" => "Koba goes on with the next step.",
          "can_undo" => true
        },
        %{
          "name" => "Do it again",
          "result" => "Koba starts the program of step #{attempt.step} again.",
          "can_undo" => false
        },
        @stop
      ],
      "recommended" => %{
        "answer" => "Stop",
        "reason" =>
          "Only a look at the real system can say it, so no other answer is safe by itself."
      },
      "waits" => "Step #{attempt.step} and all steps after it.",
      "continues" => "Nothing. Koba waits for your answer."
    })

    Attempts.update(attempt, state: "waits", message: text, watched_at: nil)
    run |> Work.update(state: "waits", message: text) |> Notice.stopped(:question)
  end

  # Other words are not a yes for a second start.
  defp sure(run, attempt, "It is done") do
    handoff = %{"result" => "done", "summary" => "The owner said that this is done."}
    handoff = if commit = commit(run), do: Map.put(handoff, "commit", commit), else: handoff
    now = DateTime.utc_now(:second)
    changes = [state: "done", message: handoff["summary"], handoff: handoff, finished_at: now]
    Attempts.update(attempt, changes)
    :go
  end

  defp sure(_run, attempt, "Do it again") do
    changes = Outcome.failed("The owner said that the program must start again.")
    proof = Map.put(attempt.proof || %{}, "stuck", true)
    Attempts.update(attempt, Map.put(changes, :proof, proof))
    :go
  end

  defp sure(run, attempt, answer) do
    now = DateTime.utc_now(:second)
    Attempts.update(attempt, state: "stopped", finished_at: now)
    if answer != "Stop", do: words(run, answer)
    :stop
  end

  # The later steps look for this commit on the server.
  defp commit(run) do
    folder = Path.join(run.clone, run.folder)

    case Command.run(["git", "-C", folder, "rev-parse", "HEAD"], env: Work.environment()) do
      {text, 0} -> String.trim(text)
      _ -> nil
    end
  end

  # Claim the launch before calling Rex. A crash after this point needs a person to inspect Rex.
  defp initial_rex(run, attempts, attempt, instructions) do
    pending = %{"rex_launch" => "pending"}

    {claimed, _} =
      Repo.update_all(
        from(a in Attempt,
          join: r in Run,
          on: r.id == a.run_id,
          where: a.id == ^attempt.id and a.proof == ^pending and is_nil(r.finished_at),
          where: a.state in ["starting", "working"]
        ),
        set: [proof: %{"rex_launch" => "claimed"}]
      )

    if claimed == 1 do
      launch(
        run,
        attempts,
        %{attempt | proof: %{"rex_launch" => "claimed"}},
        "start",
        attempt.prompt,
        instructions
      )
    end
  end

  # A title alone can name another tab. New attempts carry their durable ID.
  defp rex_label(label, attempt), do: "#{label} [#{attempt.id}]"

  # Koba ended between the start of the tab and the note about it.
  defp find(run, attempts, attempt) do
    label = rex_label(Attempts.label(attempts, attempt), attempt)

    case Rex.locate(run, label) do
      {"" <> window, block} ->
        opened(run, attempt, run.session, window, block, true)

      :missing ->
        launch_wait(
          run,
          attempt,
          "The Rex tab is missing. Inspect the session before you restart this attempt."
        )

      {:candidates, tabs} ->
        launch_wait(run, attempt, candidates(tabs))

      :unknown ->
        launch_wait(run, attempt, unknown_tab(run))
    end
  end

  defp unknown_tab(%{session: nil}),
    do: "Koba has no saved session for this step. Inspect Rex before you start again."

  defp unknown_tab(_run),
    do: "The Rex session status is unknown. Inspect it before you restart this attempt."

  defp candidates(tabs) do
    list =
      tabs
      |> Enum.take(5)
      |> Enum.map_join("; ", fn
        {window, []} -> "tab #{window}"
        {window, blocks} -> "tab #{window}, panes #{Enum.join(Enum.take(blocks, 5), ", ")}"
      end)

    "Koba cannot identify the pane of this step. Inspect these candidates in Rex: #{list}."
  end

  # The search goes on after the time limit, but the owner sees it as a decision.
  defp launch_wait(run, attempt, message) do
    attempt =
      if attempt.unanswered_at,
        do: attempt,
        else: Attempts.update(attempt, unanswered_at: DateTime.utc_now(:second))

    state = if unanswered?(attempt), do: [state: "asks"], else: []

    # The owner can stop the run, or another look can find the tab, during the search.
    {:ok, changed?} =
      Repo.transaction(fn ->
        now = lock(run.id)
        current = Repo.get(Attempt, attempt.id)

        if now && Attempts.open?(current) && current.block == nil &&
             (now.message != message or (state != [] and now.state != "asks")) do
          Work.save(now, [message: message] ++ state)
          true
        end
      end)

    if changed?, do: Work.broadcast()
    :ok
  end

  # The search for this tab had no result until now, and it can have a message on the run.
  defp found(_run, %{unanswered_at: nil}), do: []

  defp found(_run, attempt) do
    Attempts.update(attempt, unanswered_at: nil)
    state = if attempt.state == "starting", do: "starting", else: "working"
    [state: state, message: nil]
  end

  defp recovery_wait(run, message) do
    if run.message != message, do: Work.update(run, message: message)
    :ok
  end

  # The location is different at each look. After the limit of the wait, the owner must know it.
  defp recovery_wait(run, attempt, message) do
    recovery_wait(run, message)
    late(run, attempt, message)
  end

  defp scope_error(run, attempt) do
    case RexScope.check(run, attempt) do
      :ok -> nil
      {:error, message} -> message
    end
  end

  defp verify_resume(%{rex_scope: nil}, _attempt), do: :ok

  defp verify_resume(run, attempt) do
    case Rex.confirm_pane(run, attempt.window, attempt.block) do
      :ok -> :ok
      {:error, message} -> recovery_wait(run, message)
    end
  end

  defp again(run, attempts, %{kind: "program"} = attempt),
    do: again_locked(run, attempts, attempt)

  defp again(run, attempts, attempt),
    do: with_attempt_lock(attempt, fn -> again_locked(run, attempts, attempt) end)

  defp again_locked(run, attempts, attempt) do
    {attempt, _} = read(run, attempt)

    cond do
      attempt.finished_at -> next(run)
      attempt.kind == "program" -> recover_program(run, attempts, attempt)
      attempt.resume_at -> rest(run, attempts, attempt)
      Work.talked?(attempt) -> launch(run, attempts, attempt, "resume", @again)
      true -> launch(run, attempts, attempt, "start", attempt.prompt)
    end
  end

  @doc """
  The programs of a run that pauses ended. This reads the last lines of the open attempt, and then the
  attempt is `paused`: it is open, and nothing of it works. An attempt that gave its result ended as usual.
  """
  def pause_attempt(run) do
    attempt = run |> Attempts.list() |> Attempts.open()

    if attempt && attempt.kind != "owner" do
      {attempt, _} = read(%{run | block: attempt.block || run.block}, attempt)

      if attempt.finished_at == nil and Attempts.open?(attempt),
        do: Attempts.update(attempt, state: "paused", resume_at: nil, watched_at: nil)
    end

    Work.broadcast()
    :ok
  end

  @doc """
  Goes on after a pause, in the same attempt. A session continues its conversation with `--resume`, and it
  gets the words of the owner when there are some. A program starts again, and an action first looks if it
  is already done. When the pause came between two steps, the next step starts.
  """
  def continue(run, text \\ nil) do
    run = Work.get(run.id)
    attempts = Attempts.list(run)
    attempt = Attempts.open(attempts)

    cond do
      run.finished_at != nil or run.pause != nil ->
        :ok

      attempt == nil ->
        run = if text, do: words(run, text), else: run

        if run.queued_at == nil and run.state in ~w(pending starting working),
          do: go(run),
          else: :ok

      attempt.state != "paused" ->
        :ok

      true ->
        attempt = Attempts.update(attempt, state: "working", watched_at: nil, quiet: 0)

        prompt =
          "The owner paused this step, so your program ended. Go on with this step now. A command " <>
            "that worked at that time ended: look at its result before you start it again. At the end, " <>
            "give your result with the tool StructuredOutput." <>
            if(text, do: "\n\nThe owner says:\n#{text}", else: "")

        cond do
          attempt.kind == "program" ->
            # The program of a step that Koba can stop changes nothing outside, so it starts again.
            attempt =
              Attempts.update(attempt, proof: Map.delete(attempt.proof || %{}, "program_launch"))

            launch(run, attempts, attempt, "start", attempt.prompt)

          Work.talked?(attempt) ->
            launch(run, attempts, attempt, "resume", prompt)

          true ->
            launch(run, attempts, attempt, "start", attempt.prompt)
        end

        if run.engine == "flow" and Repo.get!(Attempt, attempt.id).finished_at != nil,
          do: Engine.go(run),
          else: :ok
    end
  end

  @doc "Keeps an uncertain program after repeated recovery failures."
  def crashed(run) do
    run = Work.get(run.id)
    attempt = run |> Attempts.list() |> Attempts.open()

    cond do
      run.finished_at != nil ->
        :ok

      attempt && attempt.kind == "program" ->
        message = "Koba could not recover this program. Its result is unknown."
        proof = Map.put(attempt.proof || %{}, "recovery_hold", true)
        Attempts.update(attempt, state: "waits", message: message, proof: proof)
        Work.update(run, state: "waits", message: message)
        :ok

      run.place == "headless" or attempt == nil ->
        message = "Koba could not go on with this ticket. Send a message to try again."
        if attempt && detached?(run), do: Detached.stop(run, attempt)
        if attempt, do: Attempts.update(attempt, Outcome.failed(message))
        stop(run, "failed", message)

      true ->
        :ok
    end
  end
end
