defmodule Koba.Delivery.Slow do
  @moduledoc """
  Finds what makes the delivery slow, and proves a correction with numbers (#54).

  A program calculates here, and no model reads the data. The sources are the runs and the attempts of the
  steps (K23), the checks that a program of a step recorded for a commit, and the result files of the tests
  that `scripts/test_run.pl` writes in a clone (`tmp/test-history.jsonl`).

  `report/1` gives the numbers of each repository, at most 5 findings with the largest gain first, and the
  tests that are not reliable. A finding never proposes to remove a check, a test, or an approval:
  `safe?/1` refuses such a text. `compare/2` says "faster", "the same", or "slower" only with 5 runs or more
  on each side.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Repo, Workspace}
  alias Koba.RunsReview.Usage
  alias Koba.Work.{Attempt, Run}

  @weeks 4
  @findings 5
  # Fewer runs on one side prove nothing.
  @runs 5
  # A change of less than this part is "the same".
  @same 0.1
  # The steps that are small work. A large model for them costs more than it gives.
  @small_steps [1, 6, 8, 13, 17, 18]
  @large ~r/opus/i

  @removes ~r/\b(remove|delete|skip|disable|turn off|drop|no longer run|do not run|without)\b[^.]*\b(check|checks|test|tests|approval|approvals|review|reviews|gate|hook|scan)\b/i

  @doc "The number of weeks that a report reads."
  def weeks, do: @weeks

  ## The report

  @doc """
  The report of the last weeks. Options: `:weeks`, `:repository` for one repository, `:now`, and `:tests`
  for the history of the tests in place of the files of the clones.
  """
  def report(options \\ []) do
    weeks = options[:weeks] || @weeks
    now = options[:now] || DateTime.utc_now(:second)
    since = DateTime.add(now, -weeks * 7 * 86_400)
    runs = runs(since, options[:repository])
    repositories = runs |> Enum.map(& &1.repository) |> Enum.uniq()
    tests = options[:tests] || Enum.flat_map(repositories, &history/1)
    build(runs, tests, weeks)
  end

  @doc "The same for runs and a history of tests that a caller gives. A test uses this."
  def build(runs, tests, weeks \\ @weeks) do
    projects = numbers(runs)
    unreliable = unreliable(tests)

    %{
      weeks: weeks,
      runs: length(runs),
      projects: projects,
      unreliable: unreliable,
      findings: findings(projects, unreliable, weeks)
    }
  end

  defp runs(since, repository) do
    query =
      from(r in Run,
        where: r.mode == "steps" and r.started_at >= ^since,
        order_by: [asc: r.started_at]
      )

    query =
      if repository in [nil, ""],
        do: query,
        else:
          from(r in query,
            where: fragment("lower(?)", r.repository) == ^String.downcase(repository)
          )

    runs = Repo.all(query)
    ids = Enum.map(runs, & &1.id)

    attempts =
      from(a in Attempt, where: a.run_id in ^ids, order_by: [asc: a.position])
      |> Repo.all()
      |> Enum.group_by(& &1.run_id)

    for run <- runs do
      %{
        id: run.id,
        repository: run.repository,
        number: run.number,
        started_at: run.started_at,
        finished_at: run.finished_at,
        attempts: Enum.map(attempts[run.id] || [], &attempt/1)
      }
    end
  end

  defp attempt(%Attempt{} = attempt) do
    proof = if is_map(attempt.proof), do: attempt.proof, else: %{}

    %{
      step: attempt.step,
      kind: attempt.kind,
      state: attempt.state,
      model: attempt.model || attempt.asked_model,
      cost: attempt.cost || 0.0,
      payment: attempt.payment,
      tokens_in: attempt.tokens_in,
      tokens_out: attempt.tokens_out,
      started_at: attempt.started_at,
      finished_at: attempt.finished_at,
      commit: proof["commit"],
      programs: for(%{"program" => "" <> name} <- List.wrap(proof["programs"]), do: name)
    }
  end

  ## The numbers of each repository

  @doc """
  The numbers of each repository, the one with the most time first. A run is a map with `:repository`,
  `:number`, `:started_at`, `:finished_at`, and `:attempts`. A value without data is nil, and not 0.
  """
  def numbers(runs) do
    runs
    |> Enum.group_by(&String.downcase(&1.repository || ""))
    |> Enum.map(fn {_, runs} -> project(runs) end)
    |> Enum.sort_by(&{-(&1.seconds || 0), &1.repository})
  end

  defp project(runs) do
    attempts = for run <- runs, attempt <- run.attempts, do: Map.put(attempt, :ticket, run.number)
    leads = for run <- runs, seconds = span(run.started_at, run.finished_at), do: seconds
    timed = for attempt <- attempts, seconds = seconds(attempt), do: {attempt, seconds}

    steps =
      timed
      |> Enum.group_by(fn {attempt, _} -> attempt.step end, &elem(&1, 1))
      |> Enum.map(fn {step, list} ->
        %{
          step: step,
          seconds: Enum.sum(list),
          attempts: length(list),
          middle: middle(list),
          slowest: Enum.max(list)
        }
      end)
      |> Enum.sort_by(&(-&1.seconds))

    %{
      repository: hd(runs).repository,
      runs: length(runs),
      finished: length(leads),
      # From the start of a run to its end.
      middle: middle(leads),
      slowest: if(leads != [], do: Enum.max(leads)),
      seconds: timed |> Enum.map(&elem(&1, 1)) |> Enum.sum(),
      steps: steps,
      # The time that a step waited for the owner or for another person.
      waited: sum(for {attempt, seconds} <- timed, person?(attempt), do: seconds),
      repeated: repeated(timed),
      second_try: second_try(timed),
      corrections: sum(for {%{kind: "fix"}, seconds} <- timed, do: seconds),
      small_on_large: small_on_large(attempts),
      # Only the dollars that an API key pays. One function decides this number and the text: a subscription
      # shows tokens, and never money (#168).
      cost: attempts |> Usage.parts() |> Usage.dollars(),
      use: attempts |> Usage.parts() |> Usage.cost_text()
    }
  end

  defp person?(attempt), do: attempt.kind == "owner" or attempt.state == "waits"

  # The same program passed more than one time for the same commit. Each time after the first one gave no
  # new evidence.
  defp repeated(timed) do
    timed
    |> checks()
    |> Enum.filter(fn {_, list} -> Enum.count(list, &passed?/1) > 1 end)
    |> Enum.map(fn {{commit, program}, list} ->
      [_first | again] = Enum.filter(list, &passed?/1)

      %{
        program: program,
        commit: commit,
        times: length(again) + 1,
        steps:
          again |> Enum.map(fn {attempt, _} -> attempt.step end) |> Enum.uniq() |> Enum.sort(),
        tickets: list |> Enum.map(fn {attempt, _} -> attempt.ticket end) |> Enum.uniq(),
        seconds: again |> Enum.map(&elem(&1, 1)) |> Enum.sum()
      }
    end)
    |> Enum.sort_by(&(-&1.seconds))
  end

  # The program failed and then passed for the same commit, so no file changed between the two.
  defp second_try(timed) do
    timed
    |> checks()
    |> Enum.flat_map(fn {{commit, program}, list} ->
      {failed, rest} = Enum.split_while(list, &(not passed?(&1)))

      if failed != [] and rest != [] do
        [
          %{
            program: program,
            commit: commit,
            times: length(failed),
            tickets: list |> Enum.map(fn {attempt, _} -> attempt.ticket end) |> Enum.uniq(),
            seconds: failed |> Enum.map(&elem(&1, 1)) |> Enum.sum()
          }
        ]
      else
        []
      end
    end)
    |> Enum.sort_by(&(-&1.seconds))
  end

  defp checks(timed) do
    for(
      {%{kind: "program", commit: "" <> commit, programs: [_ | _] = programs} = attempt, seconds} <-
        timed,
      attempt.state in ~w(done failed),
      do: {{commit, Enum.join(programs, " && ")}, {attempt, seconds}}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp passed?({attempt, _}), do: attempt.state == "done"

  defp small_on_large(attempts) do
    list =
      for %{step: step, model: "" <> model, kind: kind} = attempt <- attempts,
          step in @small_steps and kind in ~w(claude fix) and model =~ @large,
          do: attempt

    if list != [] do
      %{
        attempts: length(list),
        steps: list |> Enum.map(& &1.step) |> Enum.uniq() |> Enum.sort(),
        cost: list |> Usage.parts() |> Usage.dollars(),
        use: list |> Usage.parts() |> Usage.cost_text(),
        seconds: sum(for attempt <- list, seconds = seconds(attempt), do: seconds)
      }
    end
  end

  defp seconds(attempt), do: span(attempt.started_at, attempt.finished_at)

  defp span(%DateTime{} = from, %DateTime{} = to), do: max(DateTime.diff(to, from), 0)
  defp span(_, _), do: nil

  defp sum([]), do: nil
  defp sum(list), do: Enum.sum(list)

  @doc "The middle value of a list of numbers, or nil for an empty list."
  def middle([]), do: nil

  def middle(list) do
    sorted = Enum.sort(list)
    Enum.at(sorted, div(length(sorted) - 1, 2))
  end

  ## The tests that are not reliable

  @doc """
  The history of the runs of the tests in the clone of a repository and in its worktrees, the oldest first.
  Each line of `tmp/test-history.jsonl` has `content`, `started`, `seconds`, and `failed`.
  """
  def history(repository) do
    case Workspace.clone(repository) do
      "" <> folder ->
        [Path.join(folder, "tmp/test-history.jsonl")]
        |> Kernel.++(Path.wildcard(Path.join(folder, ".worktrees/*/tmp/test-history.jsonl")))
        |> Enum.flat_map(&lines/1)
        |> Enum.map(&Map.put(&1, "repository", repository))
        |> Enum.sort_by(&(&1["started"] || 0))

      _ ->
        []
    end
  end

  defp lines(path) do
    case File.read(path) do
      {:ok, text} ->
        for line <- String.split(text, "\n", trim: true),
            {:ok, %{"content" => "" <> content} = row} <- [Jason.decode(line)],
            content != "",
            do: row

      _ ->
        []
    end
  end

  @doc """
  The tests that failed and then passed for the same files. Each one has `test`, `repository`, `times`, and
  the seconds of the runs that failed because of it.
  """
  def unreliable(history) do
    history
    |> Enum.group_by(&{&1["repository"], &1["content"]})
    |> Enum.flat_map(fn {{repository, _content}, runs} ->
      runs = Enum.sort_by(runs, &(&1["started"] || 0))

      for {run, index} <- Enum.with_index(runs),
          test <- List.wrap(run["failed"]),
          # A later run of the same files where this test did not fail, and that had no failure at all
          # or other ones.
          Enum.any?(Enum.drop(runs, index + 1), &(test not in List.wrap(&1["failed"]))),
          do: {repository, test, run["seconds"] || 0}
    end)
    |> Enum.group_by(fn {repository, test, _} -> {repository, test} end, &elem(&1, 2))
    |> Enum.map(fn {{repository, test}, seconds} ->
      %{repository: repository, test: test, times: length(seconds), seconds: Enum.sum(seconds)}
    end)
    |> Enum.sort_by(&{-&1.times, -&1.seconds, &1.test})
  end

  ## The findings

  @doc "At most 5 findings, the one that saves the most time in a week first."
  def findings(projects, unreliable, weeks \\ @weeks) do
    (Enum.flat_map(projects, &of_project/1) ++ of_tests(unreliable))
    |> Enum.filter(&(safe?(&1.correction) == :ok and &1.seconds > 0))
    |> Enum.map(&Map.put(&1, :saves_a_week, div(&1.seconds, max(weeks, 1))))
    |> Enum.sort_by(&{-&1.saves_a_week, &1.key})
    |> Enum.take(@findings)
  end

  defp of_project(project) do
    name = project.repository

    repeated =
      for row <- Enum.take(project.repeated, 1) do
        all = project.repeated |> Enum.map(& &1.seconds) |> Enum.sum()

        %{
          key: "slow:#{name}:repeated_check",
          kind: "repeated_check",
          repository: name,
          title: "`#{row.program}` ran #{row.times} times for the same commit",
          numbers:
            "#{length(project.repeated)} commits had the same check more than one time. The repeats used " <>
              "#{duration(all)}. The largest one: commit #{short(row.commit)}, #{row.times} times, " <>
              "#{duration(row.seconds)} for the repeats, in the steps #{Enum.join(row.steps, ", ")}.",
          cause:
            "The program passed for commit #{short(row.commit)}, and then it started again for the same " <>
              "commit. The second result is the same evidence as the first one.",
          correction:
            "Run the program one time for each commit. Each later step and the hook of the push accept " <>
              "the saved result for exactly this commit.",
          seconds: all
        }
      end

    second =
      for row <- Enum.take(project.second_try, 1) do
        all = project.second_try |> Enum.map(& &1.seconds) |> Enum.sum()

        %{
          key: "slow:#{name}:second_try",
          kind: "second_try",
          repository: name,
          title: "`#{row.program}` failed and then passed for the same commit",
          numbers:
            "#{length(project.second_try)} commits had a failure that went away without a change. The " <>
              "failed tries used #{duration(all)}.",
          cause:
            "Commit #{short(row.commit)} failed #{row.times} times and then passed. No file changed, so " <>
              "the program or one of its tests is not reliable.",
          correction:
            "Find the test or the step that gives two results for the same files, and make it wait for " <>
              "an event in place of a fixed time.",
          seconds: all
        }
      end

    waited =
      if (project.waited || 0) > 0 do
        [
          %{
            key: "slow:#{name}:waits_for_a_person",
            kind: "waits_for_a_person",
            repository: name,
            title: "The steps waited #{duration(project.waited)} for a person",
            numbers:
              "#{project.runs} runs waited #{duration(project.waited)} for the owner or for another person.",
            cause: "A step stopped with a question or with an action that only a person can do.",
            correction:
              "Read the questions of these runs. Where the answer was the same each time, write it as " <>
                "a rule of the repository, so that the step has the answer at its start.",
            # A rule can answer only a part of the questions.
            seconds: div(project.waited, 4)
          }
        ]
      else
        []
      end

    large =
      case project.small_on_large do
        %{seconds: seconds} = row when is_integer(seconds) ->
          [
            %{
              key: "slow:#{name}:small_task_large_model",
              kind: "small_task_large_model",
              repository: name,
              title: "Small steps used a large model",
              numbers:
                "#{row.attempts} attempts of the steps #{Enum.join(row.steps, ", ")} used a large model. " <>
                  "Their use: #{row.use}. Their time: #{duration(seconds)}.",
              cause:
                "These steps read little and decide little, and the profile gives them the largest model.",
              correction:
                "Give these steps a profile with a smaller model. The steps and their evidence stay the same.",
              seconds: div(seconds, 2)
            }
          ]

        _ ->
          []
      end

    repeated ++ second ++ waited ++ large
  end

  defp of_tests(unreliable) do
    unreliable
    |> Enum.group_by(& &1.repository)
    |> Enum.map(fn {repository, tests} ->
      seconds = tests |> Enum.map(& &1.seconds) |> Enum.sum()
      first = hd(tests)

      %{
        key: "slow:#{repository}:unreliable_tests",
        kind: "unreliable_tests",
        repository: repository,
        title: "#{length(tests)} tests failed and then passed without a change",
        numbers:
          "The runs that failed because of them used #{duration(seconds)}. The first one: #{first.test}, " <>
            "#{first.times} times.",
        cause:
          "The same files gave a failure and then a pass, so the result depends on the time or on the load.",
        correction:
          "Correct each test of the list so that it waits for an event, and has its own data. Keep each test.",
        seconds: seconds
      }
    end)
  end

  defp short(commit), do: String.slice(commit, 0, 8)

  ## The rule: never less safe

  @doc """
  `:ok` for a correction that does the same work faster, or one time in place of two. `{:error, text}` for a
  text that removes a check, a test, or an approval.
  """
  def safe?(text) do
    if to_string(text) =~ @removes,
      do:
        {:error,
         "Koba refuses this proposal: it removes a check, a test, or an approval. A correction can only do the same work faster, or one time in place of two."},
      else: :ok
  end

  ## The proof

  @doc """
  Compares the seconds of equal work before and after a correction. Fewer than 5 runs on one side give
  `"not enough runs"`.
  """
  def compare(before, later) do
    base = %{
      before: middle(before),
      after: middle(later),
      runs_before: length(before),
      runs_after: length(later)
    }

    cond do
      length(before) < @runs or length(later) < @runs -> Map.put(base, :result, "not enough runs")
      base.after <= base.before * (1 - @same) -> Map.put(base, :result, "faster")
      base.after >= base.before * (1 + @same) -> Map.put(base, :result, "slower")
      true -> Map.put(base, :result, "the same")
    end
  end

  @doc """
  The proof for one repository: the time of the runs that ended before a day, and of the runs that started
  on this day or later. `step` limits it to one step, so that only equal work is compared.
  """
  def proof(repository, %Date{} = day, step \\ nil, now \\ DateTime.utc_now(:second)) do
    at = DateTime.new!(day, ~T[00:00:00])
    since = DateTime.add(at, -@weeks * 7 * 86_400)
    runs = Enum.filter(runs(since, repository), &(DateTime.compare(&1.started_at, now) != :gt))
    {later, before} = Enum.split_with(runs, &(DateTime.compare(&1.started_at, at) != :lt))
    compare(work(before, step), work(later, step))
  end

  defp work(runs, nil),
    do: for(run <- runs, seconds = span(run.started_at, run.finished_at), do: seconds)

  defp work(runs, step) do
    for run <- runs,
        list =
          for(%{step: ^step} = attempt <- run.attempts, seconds = seconds(attempt), do: seconds),
        list != [],
        do: Enum.sum(list)
  end

  ## A ticket from a finding

  @doc "The source of a draft for `Koba.Planner.Source.draft/2`: the number before, and the goal."
  def source(finding, now \\ DateTime.utc_now(:second)) do
    {year, week} = :calendar.iso_week_number(Date.to_erl(DateTime.to_date(now)))

    %{
      # One draft for a finding in a week.
      key: "#{finding.key}:#{year}-#{week}",
      kind: "finding of the delivery",
      repository: finding.repository,
      title: "Make the delivery faster: " <> finding.title,
      text:
        "Now: #{finding.numbers}\n\nCause: #{finding.cause}\n\nCorrection: #{finding.correction}\n\n" <>
          "Goal: save #{duration(finding.saves_a_week)} each week. After the release, the page Slow delivery " <>
          "measures again with 5 runs or more on each side. No check, no test, and no approval goes away.",
      time: now,
      evidence: finding.numbers,
      path: "/slow"
    }
  end

  @doc "Seconds as text, such as `2 h 5 min` or `40 s`."
  def duration(nil), do: "no data"
  def duration(seconds) when seconds < 60, do: "#{seconds} s"

  def duration(seconds) do
    {hours, minutes} = {div(seconds, 3600), div(rem(seconds, 3600), 60)}
    if hours > 0, do: "#{hours} h #{minutes} min", else: "#{minutes} min"
  end
end
