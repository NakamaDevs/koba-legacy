defmodule Koba.Work.Next do
  @moduledoc """
  Says what comes after the last attempt of a run. It reads and writes nothing. See
  `docs/specs/k23-steps-to-the-end.md`.
  """

  alias Koba.Work.{Attempts, Problem}

  @corrections 3
  @reviews 3
  @returns 2
  @attempts 40
  @open ~w(starting working)
  @good ~w(done nothing_to_do not_needed)

  @type decision ::
          {:start, 1..20}
          | {:claude, 1..20}
          | {:fix, 1..20}
          | {:break, 10}
          | {:verify, 10}
          | {:owner, 15}
          | {:ask, atom(), 1..20, String.t()}
          | {:wait, :agent | :questions | :person | :stopped}
          | :done

  @doc """
  `attempts` are in the order of their start. The options:

    * `:not_needed` - the steps that have no work for this ticket
    * `:needed_steps` - for each open question, the first step that needs its answer
    * `:review_valid?` - if the last review is still for this change
    * `:checks_valid?` - if the last checks passed for the commit that step 8 gave
    * `:gaps` - what step 2 or 3 left out of the criteria of the ticket, from `Koba.Work.Scope.gaps/2`
    * `:second_review?` - if a second reviewer must try to break this change. See `Koba.Work.SecondReview`
    * `:for_owner` - the criteria that the owner must test after the acceptance of step 15
    * `:from` - how many attempts there were when the owner last said "go on". The limits count
      only the later ones
    * `:order` - the numbers of the steps of this run in their order, when its repository has its own
      list. A number from 21 is a step that the repository added. See `Koba.Work.StepsList`
    * `:missing_evidence` - the step of the last attempt and the evidence of `.koba/steps.json` that it
      did not give
  """
  @spec after_last([struct()], keyword()) :: decision()
  def after_last(attempts, options \\ []) do
    counted = attempts |> Enum.drop(options[:from] || 0) |> Enum.reject(& &1.old)
    last = List.last(attempts)

    decision =
      cond do
        last == nil ->
          forward(0, attempts, options)

        last.old ->
          {:start, attempts |> Enum.filter(& &1.old) |> Enum.min_by(& &1.step) |> Map.get(:step)}

        last.state in @open ->
          {:wait, :agent}

        last.state == "waits" ->
          {:wait, :person}

        last.state == "stopped" ->
          {:wait, :stopped}

        stuck?(last) and stuck_before?(last, counted) ->
          {:ask, :failure, last.step, "Step #{last.step} did not end two times. #{last.message}"}

        match?(%{"refused" => true}, last.proof) ->
          {:ask, :refused, last.step, "A rule stops step #{last.step}. #{last.message}"}

        last.kind == "fix" ->
          after_fix(last)

        # Claude prepared the version, and now the program can release it.
        last.step == 16 and last.kind == "claude" and last.state in @good and
            handed_over(attempts) != [] ->
          {:start, 16}

        # The first review has no open finding, and the change is large enough or has a risk.
        last.step == 10 and last.kind == "claude" and role(last) == nil and
          last.state in ~w(done nothing_to_do) and options[:second_review?] == true ->
          {:break, 10}

        # Another session repeats each fault before it returns work.
        last.step == 10 and role(last) == "break" and last.state == "changes_needed" ->
          {:verify, 10}

        # The acceptance passed what it could, and the owner tests the rest.
        last.step == 15 and last.kind == "claude" and last.state in @good and
            options[:for_owner] not in [nil, []] ->
          {:owner, 15}

        last.state in @good and match?({_, _, _}, options[:gaps]) and
            elem(options[:gaps], 0) == last.step ->
          after_gaps(options[:gaps], counted)

        # The result is good, but the evidence that the repository asks for is not there.
        last.state in @good and match?({_, [_ | _]}, options[:missing_evidence]) and
            elem(options[:missing_evidence], 0) == last.step ->
          after_missing(options[:missing_evidence], counted)

        last.state in @good ->
          forward(last.step, attempts, options)

        last.state == "changes_needed" ->
          after_review(counted)

        last.state == "base" ->
          after_base(last, counted)

        last.state == "returned" ->
          after_return(last, counted)

        # The program found work that only Claude can do.
        last.state == "handed_over" ->
          after_handing_over(last, counted)

        # A subscription was at its limit, and another permitted profile does the step. See
        # `Koba.Work.Subscriptions`. This is not a failure of the step.
        last.state == "switched" ->
          {if(last.kind == "fix", do: :fix, else: :claude), last.step}

        last.state == "failed" ->
          after_failure(last, counted)
      end

    decision
    |> present(attempts, options)
    |> limit(length(counted))
    |> questions(options[:needed_steps] || [], options[:order])
  end

  # The step starts one more time with the names of the missing pieces. Then only the owner can go on.
  defp after_missing({step, texts}, counted) do
    tries = Enum.count(counted, &(&1.step == step and &1.state in @good))

    if tries < 2,
      do: {:start, step},
      else:
        {:ask, :missing, step,
         "Step #{step} ended #{tries} times without its evidence. #{Enum.join(texts, " ")}"}
  end

  # A repository can leave out a step that Koba goes back to. In a list without `corrections`, a review with
  # a finding goes back to `code`. Each other step that is not in the list gives its turn to the next one.
  defp present({kind, step} = decision, attempts, options)
       when kind in [:start, :claude, :fix] and is_integer(step) do
    order = options[:order]

    cond do
      order == nil or step in order -> decision
      step == 11 and 7 in order -> {:start, 7}
      true -> forward(step, attempts, options)
    end
  end

  defp present(decision, _attempts, _options), do: decision

  # One more try can name what the last one left out. Then only the owner can change the ticket.
  defp after_gaps({step, again?, items}, counted) do
    tries = Enum.count(counted, &(&1.step == step and &1.state in @good))

    if again? and tries < 2,
      do: {:start, step},
      else:
        {:ask, :scope, step,
         "#{length(items)} of the criteria of the ticket have no way to a proof."}
  end

  # The tests of the server were for a commit that the correction replaces.
  defp after_fix(%{step: 14, state: "done"}), do: {:start, 9}
  # The program runs again, also when the correction says that it failed. Its status decides.
  defp after_fix(last), do: {:start, last.step}

  # The program of the release gives its step to Claude again when the version is still wrong.
  defp after_handing_over(last, counted) do
    count = length(handed_over(counted))

    if last.step == 16 and count > @corrections,
      do: {:ask, :failure, 16, "Claude prepared the release #{count - 1} times. #{last.message}"},
      else: {:claude, last.step}
  end

  defp handed_over(attempts),
    do: Enum.filter(attempts, &(&1.step == 16 and &1.state == "handed_over" and not &1.old))

  defp forward(from, attempts, options) do
    valid = Attempts.valid(attempts)
    reviewed? = options[:review_valid?] == true and valid[10] != nil

    step =
      cond do
        # A correction is a change, so it needs a commit, the checks, and a review.
        from == 11 -> 8
        # The work exists already, and only its base is new.
        from == 6 and match?(%{state: "done"}, valid[7]) -> 9
        # Only the plan or the evidence changed, so the checks and the review are for this commit.
        from == 8 and options[:checks_valid?] == true and reviewed? -> 12
        from == 8 and options[:checks_valid?] == true -> 10
        from == 9 and reviewed? -> 12
        # The review has no finding.
        from == 10 -> 12
        true -> following(from, options[:order])
      end

    # A step of Koba that this list does not have gives its turn to the next step of the list.
    step = member(step, options[:order])
    step = between(from, step, options[:order]) || step

    cond do
      step == nil or (step > 20 and options[:order] == nil) -> :done
      step in (options[:not_needed] || []) -> forward(step, attempts, options)
      true -> {:start, step}
    end
  end

  # The step after this one. Without a list of the repository, it is the next number.
  defp following(from, nil), do: from + 1

  defp following(from, order) do
    case Enum.find_index(order, &(&1 == from)) do
      nil when from >= 20 -> nil
      # Before the first step, or a step of Koba that this list does not have.
      nil -> if((from + 1) in order, do: from + 1, else: following(from + 1, order))
      index -> Enum.at(order, index + 1)
    end
  end

  defp member(step, nil), do: step
  defp member(nil, _order), do: nil
  defp member(step, order), do: if(step in order, do: step, else: following(step, order))

  # Koba can go forward over some steps, for example from the checks to the push when the review is still
  # valid. A step that the repository added between them still runs.
  defp between(_from, _to, nil), do: nil

  defp between(from, to, order) do
    start = Enum.find_index(order, &(&1 == from)) || -1
    stop = to && Enum.find_index(order, &(&1 == to))

    if stop == nil or stop > start + 1 do
      order
      |> Enum.slice((start + 1)..((stop || length(order)) - 1)//1)
      |> Enum.find(&(&1 > 20))
    end
  end

  defp after_review(counted) do
    # The second reviewer only gives its findings to the session that repeats them.
    reviews = Enum.count(counted, &(&1.state == "changes_needed" and role(&1) != "break"))

    if reviews >= @reviews,
      do: {:ask, :reviews, 11, "#{reviews} reviews found defects."},
      else: {:start, 11}
  end

  defp after_base(last, counted) do
    if Enum.count(counted, &(&1.state == "base")) > @corrections,
      do: {:ask, :base, last.step, "The main branch changes faster than the checks run."},
      else: {:start, 6}
  end

  # The gate saves all that is missing. Koba goes to the earliest step that one of them needs, and its
  # session gets all of them. See `docs/specs/k42-no-loop.md`.
  defp after_return(last, counted) do
    missing = last.proof["missing"]
    text = Enum.map_join(missing, " ", &sentence(&1["text"]))
    steps = for %{"step" => step} when is_integer(step) <- missing, do: step
    named? = fn name -> Enum.any?(missing, &(&1["name"] == name)) end

    cond do
      # Only the owner can permit this. It has its own answers, and "Take it out" changes the files.
      named?.("control") -> {:ask, :control, last.step, text(missing, "control")}
      # A step can correct the others first. A yes of the owner is for exactly these files.
      steps != [] -> again(last, counted, Enum.min(steps), text)
      # No test can prove this, so another round gives the same. See `docs/specs/k42-no-loop.md`.
      named?.("results") -> {:ask, :results, last.step, text(missing, "results")}
      # No step can correct this.
      true -> {:ask, :evidence, last.step, text}
    end
  end

  defp again(last, counted, step, text) do
    cond do
      # A third round would give the same.
      unchanged?(last, counted) -> {:ask, :evidence, last.step, text}
      same(last, counted) > @returns -> {:ask, :evidence, last.step, text}
      true -> {:start, step}
    end
  end

  defp text(missing, name), do: Enum.find(missing, &(&1["name"] == name))["text"]

  defp sentence(text),
    do: if(String.ends_with?(text, [".", "?", "!"]), do: text, else: text <> ".")

  # How many returns had one of the conditions that a step can correct now. The largest number counts,
  # so a condition that comes again and again stops the run, also when the others change.
  defp same(last, counted) do
    returned = Enum.filter(counted, &(&1.state == "returned"))

    for name <- reasons(last), reduce: 0 do
      most -> max(most, Enum.count(returned, &(name in reasons(&1))))
    end
  end

  # If an earlier return of this step had the same conditions, the same texts, and the same digests of all
  # changed files. A proof without digests is never the same.
  defp unchanged?(last, counted) do
    seen = fn attempt ->
      texts = for missing <- attempt.proof["missing"], do: {missing["name"], missing["text"]}
      {attempt.step, Enum.sort(texts), attempt.proof["files"]}
    end

    last.proof["files"] != nil and
      Enum.any?(
        counted,
        &(&1.state == "returned" and &1.position != last.position and seen.(&1) == seen.(last))
      )
  end

  # The names of the conditions that a step can correct.
  defp reasons(attempt),
    do:
      for(
        %{"step" => step, "name" => name} when is_integer(step) <- attempt.proof["missing"],
        do: name
      )

  defp stuck?(attempt), do: match?(%{"stuck" => true}, attempt.proof)

  defp stuck_before?(last, counted) do
    counted
    |> Enum.reverse()
    |> Enum.take_while(&(&1.step == last.step))
    |> Enum.count(&(&1.kind == last.kind and stuck?(&1)))
    |> Kernel.>(1)
  end

  # The failures of this step since it last ended well.
  defp after_failure(last, counted) do
    failures =
      counted
      |> Enum.reverse()
      |> Enum.take_while(&(&1.step == last.step))
      |> Enum.count(&(&1.kind == last.kind and &1.state == "failed"))

    text = "Step #{last.step} failed #{failures} times. #{last.message}"
    class = Problem.class(last)

    # A new cause is a new problem, so it gets its own corrections. The step as a whole keeps a limit.
    same = Problem.repeats(last, counted)
    spent = Problem.correction_cost(counted)
    limit = Problem.cost_limit()

    cond do
      # A second session of the review starts again as what it was, and not as a first review.
      role(last) in ~w(break verify) and failures <= 1 ->
        {String.to_existing_atom(role(last)), last.step}

      # Claude cannot correct a program that only waits, so it starts again.
      stuck?(last) ->
        {:start, last.step}

      # The correction found that it cannot help, and the program gave the same. Another one costs the same.
      said = cannot_help(last, counted) ->
        {:ask, :failure, last.step, "#{text} #{said}"}

      # Koba does not know what the operation did, so it does not do it again.
      class == "unknown" and last.kind == "program" ->
        {:ask, :failure, last.step, "#{text} Koba does not know the result of this operation."}

      # A wait for a computer or an account needs no correction. The step starts again a small number of times.
      class == "infrastructure" and same <= @corrections ->
        {:start, last.step}

      last.kind == "program" and (same > @corrections or failures > 2 * @corrections) ->
        {:ask, :failure, last.step, text}

      last.kind == "program" and limit != nil and spent >= limit ->
        {:ask, :failure, last.step,
         "#{text} The corrections of this ticket cost $#{Float.round(spent / 1, 2)} at API prices, and the limit is $#{limit}."}

      last.kind == "program" ->
        {:fix, last.step}

      failures > 1 ->
        {:ask, :failure, last.step, text}

      true ->
        {:start, last.step}
    end
  end

  # The words of a failed correction directly before this program. A session without a result says nothing.
  defp cannot_help(%{kind: "program", step: step}, counted) do
    case Enum.at(counted, -2) do
      %{kind: "fix", state: "failed", step: ^step, handoff: %{"summary" => said}} -> said
      _ -> nil
    end
  end

  defp cannot_help(_last, _counted), do: nil

  defp role(attempt), do: Map.get(attempt, :role)

  defp limit({kind, step}, count)
       when kind in [:start, :claude, :fix, :break, :verify] and count >= @attempts,
       do: {:ask, :limit, step, "Koba started #{count} attempts for this ticket."}

  defp limit(decision, _count), do: decision

  # A question stops only the first step that needs its answer.
  defp questions({kind, step} = decision, needed, order)
       when kind in [:start, :claude, :fix, :break, :verify],
       do:
         if(Enum.any?(needed, &not_after?(&1, step, order)),
           do: {:wait, :questions},
           else: decision
         )

  defp questions(decision, _needed, _order), do: decision

  # If the first step is this one or before it, by the place in the list of the run.
  defp not_after?(first, step, nil), do: first <= step

  defp not_after?(first, step, order) do
    a = Enum.find_index(order, &(&1 == first))
    b = Enum.find_index(order, &(&1 == step))
    if a && b, do: a <= b, else: first <= step
  end
end
