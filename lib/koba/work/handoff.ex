defmodule Koba.Work.Handoff do
  @moduledoc """
  What a step gives to the later steps. See `docs/specs/k23-steps-to-the-end.md`.

  `check/2` does the same check as `priv/work/event.pl`, which can be on another computer. The
  examples in `test/support/handoffs.json` go through both.
  """

  alias Koba.Work.{Artifacts, Question}

  @limit 6_000
  @results ~w(done nothing_to_do changes_needed failed)
  @reasons ~w(release_without_evidence destroys_data cost_or_public product_choice)
  # When a proof of a criterion of the ticket is possible.
  @times ["now", "after the release", "not possible"]
  @lists ~w(decisions files evidence criteria findings questions)
  # What the acceptance of step 15 says about one criterion. See `Koba.Work.Acceptance`.
  @verdicts ~w(passed failed not_proven)

  # What each step gets, by the number of the step that made it. `:all` leaves out the reasons and
  # the other options of the decisions.
  @needs %{
    1 => [],
    2 => [{1, :all}],
    3 => [{1, ~w(summary)}, {2, :all}],
    4 => [],
    5 => [{2, ~w(files evidence)}, {3, :all}, {4, ~w(decisions)}],
    6 => [],
    7 => [
      {2, ~w(evidence)},
      {3, ~w(criteria decisions files)},
      {4, ~w(decisions)},
      {5, :all},
      {6, ~w(summary)}
    ],
    8 => [{3, ~w(files)}, {5, ~w(files)}, {7, ~w(files summary)}, {11, ~w(files summary)}],
    9 => [{8, ~w(commit)}],
    10 => [
      {3, ~w(criteria decisions files)},
      {4, ~w(decisions)},
      {5, ~w(files)},
      {7, ~w(evidence)},
      {8, ~w(commit)},
      {9, ~w(evidence)},
      {10, ~w(findings)},
      {11, ~w(evidence)}
    ],
    11 => [
      {3, ~w(criteria)},
      {4, ~w(decisions)},
      {5, ~w(files)},
      {9, ~w(evidence)},
      {10, ~w(findings)}
    ],
    12 => [
      {3, ~w(criteria)},
      {5, ~w(files)},
      {7, ~w(evidence decisions)},
      {8, ~w(commit)},
      {9, ~w(evidence decisions)},
      {10, ~w(findings data)},
      {11, ~w(evidence decisions)}
    ],
    13 => [{12, ~w(commit pull_request)}],
    14 => [{13, ~w(commit)}],
    # The acceptance gets the criteria and the evidence, and not the words of the session that built the change.
    15 => [
      {3, ~w(criteria)},
      {7, ~w(evidence)},
      {9, ~w(evidence)},
      {11, ~w(evidence)},
      {13, ~w(commit)},
      {14, ~w(commit evidence)}
    ],
    16 => [
      {3, ~w(criteria)},
      {5, ~w(files)},
      {7, ~w(summary evidence decisions)},
      {8, ~w(commit)},
      {9, ~w(evidence decisions)},
      {10, ~w(findings data)},
      {11, ~w(evidence decisions)},
      {14, ~w(evidence)},
      {15, ~w(result)}
    ],
    17 => [{14, ~w(evidence)}, {16, ~w(commit version)}],
    18 => [{16, ~w(version)}, {17, ~w(summary)}],
    19 => [{3, ~w(criteria)}, {16, ~w(version)}, {17, ~w(evidence)}, {18, ~w(summary)}],
    # The report says first what is true now: the version, and what step 19 saw on the real system.
    20 =>
      for(
        step <- 1..19,
        do:
          {step,
           ~w(summary questions) ++ Map.get(%{16 => ~w(version), 19 => ~w(evidence)}, step, [])}
      )
  }

  # These sources exist only after a return or a correction, so their absence is not news.
  @sometimes [{8, 11}, {10, 10}, {10, 11}, {12, 11}, {15, 11}, {16, 11}]

  def reasons, do: @reasons
  def needs, do: @needs
  def times, do: @times
  def verdicts, do: @verdicts

  @doc "Gives only the parts that Koba knows, or each wrong part."
  def check(%{} = given, step) do
    data = Map.merge(Map.new(@lists, &{&1, []}), given)

    errors =
      size(given) ++
        result(data["result"], step) ++
        summary(data["summary"]) ++
        list(data["decisions"], "decisions", 20, &decision/2) ++
        list(data["files"], "files", 100, &file/2) ++
        list(Map.get(data, "artifacts", []), "artifacts", 12, &artifact/2) ++
        list(Map.get(data, "facts", []), "facts", 5, &text(&1, &2, 200)) ++
        list(data["evidence"], "evidence", 40, &evidence/2) ++
        list(data["criteria"], "criteria", 40, &criterion(&1, &2, step)) ++
        list(data["findings"], "findings", 20, &finding/2) ++
        list(Map.get(data, "acceptance", []), "acceptance", 40, &verdict/2) ++
        growth(data["growth"]) ++
        data(data["data"]) ++
        questions(data["questions"])

    if errors == [], do: {:ok, known(data)}, else: {:error, errors}
  end

  def check(_data, _step), do: {:error, ["the file is not an object"]}

  @doc """
  The parts that this step gets, in the order of the steps. `handoffs` has the handoff of the
  newest attempt that counts, by step. A source without a handoff is `:missing`.
  """
  def for_step(4, handoffs) do
    for {step, handoff} <- Enum.sort(handoffs), step < 4, handoff["questions"] not in [nil, []] do
      {step, Map.take(handoff, ~w(questions))}
    end
  end

  def for_step(step, handoffs) do
    # A step that a repository added gets its parts from `context` in `.koba/steps.json`.
    for {source, parts} <- @needs[step] || [],
        # A plain `handoff = nil` would be a filter, and the source would silently not be there.
        handoff <- [handoffs[source]],
        handoff != nil or {step, source} not in @sometimes do
      {source, if(handoff, do: take(handoff, parts), else: :missing)}
    end
  end

  # The facts go to `Koba.Memory`, and a later step gets them from there.
  defp take(handoff, :all), do: handoff |> Map.drop(~w(questions facts)) |> short()
  defp take(handoff, parts), do: handoff |> Map.take(parts) |> short()

  defp short(%{"decisions" => decisions} = handoff),
    do: %{handoff | "decisions" => Enum.map(decisions, &Map.take(&1, ~w(text evidence)))}

  defp short(handoff), do: handoff

  defp size(data),
    do:
      if(byte_size(Jason.encode!(data)) > @limit,
        do: ["the handoff has more than 6,000 bytes"],
        else: []
      )

  defp result(nil, _step), do: ["result is missing"]
  defp result("changes_needed", 10), do: []
  defp result("changes_needed", _step), do: ["result can be changes_needed only in step 10"]

  defp result(result, _step),
    do:
      if(result in @results, do: [], else: ["result is not one of #{Enum.join(@results, ", ")}"])

  defp summary(value) do
    with [] <- text(value, "summary", 400),
         true <- byte_size(value) > 400,
         do: ["summary has more than 400 bytes"],
         else: (
           false -> []
           errors -> errors
         )
  end

  defp decision(%{} = decision, at) do
    text(decision["text"], "#{at}.text", 300) ++
      text(decision["reason"], "#{at}.reason", 300) ++
      list(decision["options"] || [], "#{at}.options", 4, &text(&1, &2, 200)) ++
      list(decision["evidence"] || [], "#{at}.evidence", 5, &text(&1, &2, 200))
  end

  defp decision(_, at), do: ["#{at} is not an object"]

  defp file(value, at) do
    with [] <- text(value, at, 300) do
      if value =~ ~r{\A[/~]} or ".." in String.split(value, "/"),
        do: ["#{at} is not a path in the worktree"],
        else: []
    end
  end

  # A text alone is only the word of a model, and the check of the evidence does not count it.
  defp evidence(%{} = evidence, at) do
    proof =
      case Enum.filter(~w(test command checked text), &(evidence[&1] != nil)) do
        ["test"] -> file(evidence["test"], "#{at}.test")
        [kind] -> text(evidence[kind], "#{at}.#{kind}", 300)
        _ -> ["#{at} does not have exactly one of test, command, checked, and text"]
      end

    if(evidence["criterion"] == nil and evidence["checked"] == nil,
      do: [],
      else: identifier(evidence["criterion"], "#{at}.criterion")
    ) ++ proof
  end

  defp evidence(_, at), do: ["#{at} is not an object"]

  defp artifact(%{} = value, at) do
    kind = if value["kind"] in Artifacts.kinds(), do: [], else: ["#{at}.kind is not supported"]
    ref = text(value["ref"], "#{at}.ref", 300)

    ref =
      if ref == [] and not Artifacts.safe?(value["ref"]),
        do: ["#{at}.ref is not a safe reference"],
        else: ref

    kind ++ text(value["label"], "#{at}.label", 100) ++ ref
  end

  defp artifact(_, at), do: ["#{at} is not an object"]

  # Triage answers for a criterion of the ticket. It writes the text only when the ticket has none.
  defp criterion(%{} = criterion, at, 2) do
    answer = criterion["when"]

    identifier(criterion["id"], "#{at}.id") ++
      if(criterion["text"] == nil, do: [], else: text(criterion["text"], "#{at}.text", 300)) ++
      if(answer in @times,
        do: [],
        else: ["#{at}.when is not one of #{Enum.join(@times, ", ")}"]
      ) ++
      if(answer == "now" and criterion["reason"] == nil,
        do: [],
        else: text(criterion["reason"], "#{at}.reason", 300)
      )
  end

  defp criterion(%{} = criterion, at, _step) do
    identifier(criterion["id"], "#{at}.id") ++
      text(criterion["text"], "#{at}.text", 300) ++
      flag(criterion["owner"] || false, "#{at}.owner") ++
      owner_reason(criterion, at) ++
      list(criterion["covers"] || [], "#{at}.covers", 40, &identifier/2)
  end

  defp criterion(_, at, _step), do: ["#{at} is not an object"]

  # Only the owner tests a criterion with `owner`, so it must say why no program and no agent can prove it.
  defp owner_reason(%{"owner" => true} = criterion, at) do
    case text(criterion["reason"], "#{at}.reason", 300) do
      [] ->
        []

      [error | _] ->
        [
          "#{error}. A criterion with owner needs the reason why no program and no agent can prove it"
        ]
    end
  end

  defp owner_reason(%{"reason" => reason}, at) when reason != nil,
    do: text(reason, "#{at}.reason", 300)

  defp owner_reason(_criterion, _at), do: []

  defp finding(%{} = finding, at) do
    text(finding["text"], "#{at}.text", 300) ++
      if(finding["file"] == nil, do: [], else: file(finding["file"], "#{at}.file")) ++
      flag(finding["open"], "#{at}.open") ++
      if(finding["repeat"] == nil, do: [], else: text(finding["repeat"], "#{at}.repeat", 300)) ++
      if(finding["reason"] == nil, do: [], else: text(finding["reason"], "#{at}.reason", 300)) ++
      remove(finding["remove"], finding["open"], at)
  end

  defp finding(_, at), do: ["#{at} is not an object"]

  # A removal says why the behavior stays the same, and if it touches a check that protects the owner. No
  # agent removes such a check, so this finding is never open. See `docs/specs/k88-look-for-what-can-go.md`.
  defp remove(nil, _open, _at), do: []

  defp remove(%{} = remove, open, at) do
    text(remove["same"], "#{at}.remove.same", 300) ++
      flag(remove["guard"], "#{at}.remove.guard") ++
      if(remove["guard"] == true and open == true,
        do: [
          "#{at} is open and removes a check of permissions, of secrets, or of a loss of data. " <>
            "Give it with open false. Only the owner can decide it"
        ],
        else: []
      )
  end

  defp remove(_, _open, at), do: ["#{at}.remove is not an object"]

  defp growth(nil), do: []
  defp growth(value), do: text(value, "growth", 300)

  # Words without evidence prove nothing, and the evidence is for one commit.
  defp verdict(%{} = verdict, at) do
    result = verdict["result"]

    identifier(verdict["criterion"], "#{at}.criterion") ++
      if(result in @verdicts,
        do: [],
        else: ["#{at}.result is not one of #{Enum.join(@verdicts, ", ")}"]
      ) ++
      if(result == "not_proven" and verdict["evidence"] == nil,
        do: [],
        else: text(verdict["evidence"], "#{at}.evidence", 300)
      ) ++
      if(result == "not_proven" and verdict["commit"] == nil,
        do: [],
        else: commit(verdict["commit"] || "", "#{at}.commit")
      )
  end

  defp verdict(_, at), do: ["#{at} is not an object"]

  defp data(nil), do: []

  defp data(%{} = data) do
    flag(data["destroys"], "data.destroys") ++
      if(data["way_back"] == nil, do: [], else: text(data["way_back"], "data.way_back", 300))
  end

  defp data(_), do: ["data is not an object"]

  defp questions([]), do: []

  defp questions(questions) do
    case Question.check(%{"questions" => questions}) do
      {:error, errors} ->
        errors

      {:ok, _} ->
        for {question, index} <- Enum.with_index(questions),
            error <- question(question, "questions[#{index}]"),
            do: error
    end
  end

  defp question(question, at) do
    reason =
      if question["reason"] in @reasons,
        do: [],
        else: ["#{at}.reason is not one of #{Enum.join(@reasons, ", ")}. Decide by yourself."]

    needed =
      if question["needed_step"] in 1..20,
        do: [],
        else: ["#{at}.needed_step is not a number from 1 to 20"]

    reason ++ needed ++ commit(question["commit"], "#{at}.commit")
  end

  # Only `event.pl` can ask Git if the commit is on the branch.
  defp commit(nil, _at), do: []

  defp commit(value, at) do
    with [] <- text(value, at, 64) do
      if value =~ ~r/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/,
        do: [],
        else: ["#{at} is not the full SHA of a commit"]
    end
  end

  defp identifier(value, at) do
    with [] <- text(value, at, 40) do
      if value =~ ~r/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/, do: [], else: ["#{at} is not an identifier"]
    end
  end

  defp flag(value, _at) when is_boolean(value), do: []
  defp flag(nil, at), do: ["#{at} is missing"]
  defp flag(_, at), do: ["#{at} is not true or false"]

  defp list(values, at, max, check) when is_list(values) do
    if length(values) <= max do
      values
      |> Enum.with_index()
      |> Enum.flat_map(fn {value, index} -> check.(value, "#{at}[#{index}]") end)
    else
      ["#{at} has #{length(values)} parts, and must have 0 to #{max}"]
    end
  end

  defp list(_, at, _max, _check), do: ["#{at} is not a list"]

  # The same words as `Koba.Work.Question`.
  defp text(nil, at, _max), do: ["#{at} is missing"]

  defp text("" <> value, at, max) do
    size = length(String.codepoints(value))

    cond do
      value =~ ~r/\A *\z/ -> ["#{at} is missing"]
      value =~ ~r/[\x00-\x1f\x7f]/ -> ["#{at} has a line break or a control character"]
      size > max -> ["#{at} has #{size} characters, and #{max} is the limit"]
      true -> []
    end
  end

  defp text(_, at, _max), do: ["#{at} is not a text"]

  defp known(data) do
    questions =
      if data["questions"] == [] do
        []
      else
        {:ok, parts} = Question.check(%{"questions" => data["questions"]})

        Enum.zip_with(parts, data["questions"], fn parts, question ->
          Map.merge(
            parts,
            question
            |> Map.take(~w(reason needed_step commit))
            |> Map.reject(&(elem(&1, 1) == nil))
          )
        end)
      end

    data
    |> Map.take(~w(result summary files data artifacts facts acceptance growth) ++ @lists)
    |> Map.replace_lazy("acceptance", &each(&1, ~w(criterion result evidence commit)))
    |> Map.replace_lazy("artifacts", &each(&1, ~w(kind label ref)))
    |> Map.merge(%{
      "decisions" => each(data["decisions"], ~w(text reason options evidence)),
      "evidence" => each(data["evidence"], ~w(criterion test command checked text)),
      "criteria" => each(data["criteria"], ~w(id text owner when reason covers)),
      "findings" => each(data["findings"], ~w(text file open remove repeat reason)),
      "questions" => questions
    })
  end

  defp each(values, keys), do: Enum.map(values, &Map.take(&1, keys))
end
