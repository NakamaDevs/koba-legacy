defmodule Koba.Work.Evidence do
  @moduledoc """
  Makes the input of the programs of a step from the attempts of a run: the parts of the earlier
  steps, and for an action also what `priv/work/gate.pl` checks. See
  `docs/specs/k23-steps-to-the-end.md`.
  """

  alias Koba.{Observer, Repo}
  alias Koba.Tasks.{Catalog, Checks}
  alias Koba.Work.{Attempts, Handoff, Questions, Scope}

  # The steps that act outside the worktree.
  @acts [12, 16, 17]
  @good ~w(done nothing_to_do changes_needed)
  # Only these can change after the review, because a release writes its version there.
  @version_files ~r{(?:\A|/)(?:CHANGELOG(?:\.\w+)?|VERSION|version\.\w+|mix\.exs|package(?:-lock)?\.json|Cargo\.(?:toml|lock)|pubspec\.yaml|pyproject\.toml)\z}
  # The text of a ticket goes through the arguments of a program, which have a limit.
  @text 30_000
  # With more changed files than this, a later review is a full one.
  @short_review 100

  def acts?(step), do: step in @acts

  @doc "The newest handoff of each step. The answers of the owner are the decisions of step 4."
  def handoffs(run, attempts) do
    answers =
      for question <- Questions.all(run),
          question.state == "answered",
          not koba?(question),
          do: %{
            "text" => "#{question.parts["question"]} #{from(question)}: #{question.answer}",
            "evidence" => []
          }

    handoffs = Attempts.handoffs(attempts)
    if answers == [], do: handoffs, else: Map.put(handoffs, 4, %{"decisions" => answers})
  end

  # A program can answer from the API, and its words are not the words of the owner.
  defp from(%{closed_by: "api"}), do: "An answer from the API"
  defp from(_question), do: "The owner"

  def koba?(question), do: String.starts_with?(question.reason || "", "koba:")

  @doc """
  What `program.pl` gets as `input.json`. `acting` has the programs of the repository that push,
  release, or deploy.
  """
  def input(run, step, attempts, default_branch, acting) do
    handoffs = handoffs(run, attempts)

    input = %{
      step: step,
      ticket: ticket(run, step),
      branch: run.branch,
      default_branch: default_branch,
      parts:
        for({from, %{} = part} <- Handoff.for_step(step, handoffs), into: %{}, do: {from, part})
    }

    input = account(input, run)

    cond do
      step == 1 ->
        Map.put(input, :others, others(run))

      step == 8 ->
        Map.merge(input, %{
          question_commits: Questions.commits(run),
          after_release: Scope.after_release(run, attempts)
        })

      step == 9 ->
        Map.merge(input, %{
          checks: checks(run.repository),
          question_commits: Questions.commits(run)
        })

      step == 14 ->
        Map.put(input, :checks, checks(run.repository))

      step == 20 ->
        Map.merge(input, %{
          proofs: proofs(attempts),
          left_open: run.left_open || [],
          tracker_writes: Koba.TrackerWrites.on?(run.repository)
        })

      acts?(step) ->
        input
        |> Map.merge(gate(run, step, attempts, handoffs, default_branch))
        |> Map.put(:action_programs, acting)

      true ->
        input
    end
  end

  # Only the name: the program asks `gh` for the token. The `gh` of another computer has its own accounts.
  defp account(input, run) do
    name = Koba.GitHub.Token.account()
    if name && !run.server, do: Map.put(input, :github_account, name), else: input
  end

  defp ticket(run, step) do
    ticket = %{number: run.number, reference: reference(run.number), title: run.title}
    if step == 1, do: Map.merge(ticket, text(run)), else: ticket
  end

  defp reference(number), do: if(number =~ ~r/\A\d+\z/, do: "##{number}", else: number)

  # Without the text, the steps that need it can still read the ticket by themselves.
  defp text(run) do
    case Scope.ticket(run) do
      {:ok, ticket} ->
        comments =
          ticket.comments
          |> Enum.reverse()
          |> Enum.reduce({[], @text}, fn comment, {kept, left} ->
            body = cut(comment.body || "", left)
            {[%{author: comment.author, body: body} | kept], left - byte_size(body)}
          end)
          |> elem(0)
          |> Enum.reject(&(&1.body == ""))

        %{
          title: ticket.title,
          body: cut(ticket.body || "", @text),
          comments: comments,
          # Only the number and the accounts of the comments that Koba left out. See `Koba.Trusted`.
          omitted: Koba.Trusted.omitted_text(Map.get(ticket, :omitted))
        }

      {:error, reason} ->
        %{
          body:
            "Koba could not read the ticket: #{Koba.Tasks.message(reason)}. Read it yourself.",
          comments: []
        }
    end
  end

  defp cut(text, size) when byte_size(text) <= size, do: text

  defp cut(text, size) when size > 0,
    do: (text |> binary_part(0, size) |> String.replace_invalid("")) <> " [cut]"

  defp cut(_text, _size), do: ""

  defp others(run) do
    for ticket <- Observer.report(run.repository).tickets,
        to_string(ticket.number) != run.number,
        do: %{reference: reference(to_string(ticket.number)), title: ticket.title}
  end

  @doc "The checks that a repository defines (K13), as its default branch has them."
  def checks(repository) do
    row =
      Enum.find(
        Repo.all(Catalog),
        &(String.downcase(&1.repository) == String.downcase(repository))
      )

    for step <- Checks.steps(["checks"], (row && row.tasks) || []), do: step["name"]
  end

  defp proofs(attempts) do
    for {step, %{proof: %{"action" => _} = proof}} <- Attempts.valid(attempts),
        acts?(step),
        into: %{},
        do: {step, Map.take(proof, ~w(action commit result owner conditions))}
  end

  # The proof of each earlier push, release, and deployment. The owner can go back to a step, but the
  # server keeps the work.
  defp acted(attempts) do
    for %{step: step, state: state, proof: %{} = proof} <- attempts,
        step in @acts and state in @good,
        do: proof
  end

  # The digests of the files that are already on the server. A proof of an older Koba has none.
  defp pushed(attempts), do: for(%{"files" => %{} = files} <- acted(attempts), do: files)

  @doc """
  If the change is the one that the last review saw, except for the files of a version, and for a file
  that an earlier push took as the review saw it. A review with a finding is never valid, also when step
  11 changed nothing.
  """
  def review_valid?(attempts) do
    valid = Attempts.valid(attempts)
    checked = digests(valid[9])
    reviewed = if match?(%{state: "done"}, valid[10]), do: digests(valid[10])
    version = version_files(attempts)

    checked != nil and reviewed != nil and
      Map.drop(checked, version) ==
        reviewed |> Map.drop(version) |> Map.reject(&on_main?(&1, checked, pushed(attempts)))
  end

  @doc """
  If the last checks are still for the branch: step 8 came after them and made no new commit, and they
  passed in a clean worktree. Then only the plan or the evidence changed. When this is not sure, it is
  false, and the checks run again. See `docs/specs/k42-no-loop.md`.
  """
  def checks_valid?(attempts) do
    valid = Attempts.valid(attempts)

    with %{state: state, kind: "program", handoff: %{"commit" => "" <> commit}} = commit_step
         when state in ~w(done nothing_to_do) <- valid[8],
         %{state: "done", kind: "program", proof: %{"status" => 0, "clean" => true} = proof} =
           checks <- valid[9] do
      checks.position < commit_step.position and proof["commit"] == commit
    else
      _ -> false
    end
  end

  @doc """
  What a later review must read: the files with another digest than in the last review, and its open
  findings. Nil when only a full review is right. See `docs/specs/k50-model-of-a-step.md`.
  """
  def last_review(attempts) do
    counted = Enum.reject(attempts, & &1.old)
    checks = Attempts.valid(attempts)[9]

    review =
      counted
      |> Enum.filter(&(&1.step == 10 and &1.kind == "claude" and &1.state in @good))
      |> List.last()

    with %{handoff: %{} = handoff, proof: %{"review" => %{"commit" => commit}}} <- review,
         %{} = reviewed <- digests(review),
         %{} = now <- digests(checks),
         true <- checks.position > review.position,
         files = for({file, _} <- Map.merge(reviewed, now), now[file] != reviewed[file], do: file),
         true <- length(files) <= @short_review do
      open = for %{"open" => true} = finding <- handoff["findings"] || [], do: finding
      %{commit: commit, files: Enum.sort(files), open: open, data: handoff["data"]}
    else
      _ -> nil
    end
  end

  defp on_main?({file, digest}, checked, pushed),
    do: not is_map_key(checked, file) and Enum.any?(pushed, &(&1[file] == digest))

  defp digests(%{proof: %{"review" => %{"files" => files}}}), do: files
  defp digests(_), do: nil

  defp gate(run, step, attempts, handoffs, default_branch) do
    counted = Enum.reject(attempts, & &1.old)
    corrected = Enum.filter(counted, &(&1.step in [7, 9, 11] or &1.kind == "fix"))
    good = Enum.filter(corrected, &(&1.handoff != nil and &1.state in @good))
    after_release = Scope.after_release(run, attempts)
    criteria = (handoffs[3] || %{})["criteria"] || []

    %{
      base: "refs/remotes/origin/#{default_branch}",
      pushed: pushed(attempts),
      # The first push asked the owner, and a release or a deployment asks again.
      data_before: step != 12 and Enum.any?(acted(attempts), &lost_data?/1),
      # The push and the release do not wait for a proof of the released system, and never count it.
      criteria: Enum.reject(criteria, &Scope.waits?(&1, after_release)),
      after_release: after_release,
      # An earlier proof still counts. The check looks at each one again.
      evidence: Enum.flat_map(good, &(&1.handoff["evidence"] || [])),
      owner_results: owner_results(step, handoffs),
      owner_yes: owner_yes(run, attempts),
      owner_control: owner_control(run, attempts),
      owner_accepted: owner_accepted(run, attempts),
      checks: last_checks(counted),
      review: review(counted),
      # The walkthrough of the ticket is always in the plan, also when step 5 did not name it (#45).
      planned:
        Enum.flat_map([3, 5], &((handoffs[&1] || %{})["files"] || [])) ++
          [Koba.Walkthrough.path(run.number)],
      decided:
        for(
          attempt <- good,
          decision <- attempt.handoff["decisions"] || [],
          file <- decision["evidence"] || [],
          do: file
        ),
      version_files: version_files(attempts)
    }
  end

  defp version_files(attempts) do
    for %{step: 16, kind: "claude", old: false, handoff: %{"files" => files}} <- attempts,
        file <- files,
        file =~ @version_files,
        uniq: true,
        do: file
  end

  # The test of the owner comes after the push to the main branch, and before a release.
  defp owner_results(step, handoffs) do
    tested? = match?(%{"result" => "done"}, handoffs[15])

    for %{"id" => id, "owner" => true} <- (handoffs[3] || %{})["criteria"] || [],
        tested? or step == 12,
        into: %{},
        do:
          {id,
           if(tested?, do: "the result of the owner", else: "the owner tests this in step 15")}
  end

  defp owner_yes(run, attempts) do
    run
    |> Questions.all()
    |> Enum.filter(&(&1.reason == "koba:evidence" and &1.answer == "Do it"))
    |> List.last()
    |> case do
      nil ->
        nil

      question ->
        Enum.find(attempts, &(&1.id == question.attempt_id)).proof |> Map.take(~w(action commit))
    end
  end

  # The digests come from the proof of the check, and only the answer of the owner to this question of
  # Koba counts. The last answer wins, so "Take it out" also removes an earlier yes.
  defp owner_control(run, attempts) do
    with %{answer: "Do it"} = question <- control_answer(run),
         %{proof: %{"control" => %{"files" => files}}} <-
           Enum.find(attempts, &(&1.id == question.attempt_id)) do
      files
    else
      _ -> nil
    end
  end

  # The results that no test can prove, as the owner saw them. The last answer wins.
  defp owner_accepted(run, attempts) do
    last =
      run
      |> Questions.all()
      |> Enum.filter(&(&1.reason == "koba:results" and &1.state == "answered"))
      |> List.last()

    with %{answer: "Accept"} <- last,
         %{proof: %{"results" => results}} <- Enum.find(attempts, &(&1.id == last.attempt_id)) do
      results
    else
      _ -> nil
    end
  end

  @doc "The last question about control files that has an answer of the owner, or nil."
  def control_answer(run) do
    run
    |> Questions.all()
    |> Enum.filter(&(&1.reason == "koba:control" and &1.state == "answered"))
    |> List.last()
  end

  @doc "Each decision of an agent that names one of these files in its evidence."
  def reasons(attempts, files) do
    names = Enum.map_join(files, "|", &Regex.escape/1)
    named = Regex.compile!("(?<![\\w./-])(?:#{names})(?![\\w/-])", "u")

    for %{old: false, state: state, handoff: %{} = handoff, step: step} <- attempts,
        state in @good,
        decision <- handoff["decisions"] || [],
        Enum.any?(decision["evidence"] || [], &(&1 =~ named)),
        do: %{"step" => step, "text" => decision["text"], "reason" => decision["reason"]}
  end

  defp lost_data?(proof),
    do: Enum.any?(proof["conditions"] || [], &(&1["name"] == "data" and not &1["ok"]))

  defp last_checks(counted) do
    with %{proof: %{"status" => status} = proof} <-
           counted |> Enum.filter(&(&1.step == 9 and &1.kind == "program")) |> List.last() do
      names = for %{"program" => name} <- proof["programs"] || [], do: name

      %{
        commit: proof["commit"],
        clean: proof["clean"],
        passed: status == 0,
        names: names,
        none: names == ["koba:checks"] and proof["output"] =~ "This repository has no checks."
      }
    else
      _ -> nil
    end
  end

  defp review(counted) do
    with %{handoff: %{} = handoff, proof: %{"review" => review}} <-
           counted |> Enum.filter(&(&1.step == 10 and &1.state in @good)) |> List.last() do
      # A second session of the review gives `data` again, and the word of the first review counts.
      first = Koba.Work.SecondReview.first(counted)
      data = if first, do: Map.take(first.handoff, ~w(data)), else: %{}
      review |> Map.merge(Map.take(handoff, ~w(findings data))) |> Map.merge(data)
    else
      _ -> nil
    end
  end
end
