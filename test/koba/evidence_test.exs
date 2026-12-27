defmodule Koba.EvidenceTest do
  @moduledoc "What a run gives to the check before an action. See `docs/specs/k28-ask-at-once.md`."
  use Koba.DataCase, async: true

  import Koba.AgentFixture, only: [question: 0]

  alias Koba.Repo
  alias Koba.Work.{Attempts, Evidence, Questions, Run}

  @now ~U[2026-12-26 10:00:00Z]

  # `tries` has the step, the kind, the state, and other fields of each attempt.
  defp run!(tries) do
    run =
      Repo.insert!(%Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "#{System.unique_integer([:positive])}",
        title: "Search",
        place: "headless",
        mode: "steps",
        clone: "repo",
        folder: ".worktrees/GH-7-search",
        branch: "feat/GH-7-search",
        started_at: @now,
        changed_at: @now
      })

    for {step, kind, state, more} <- tries, reduce: [] do
      attempts ->
        {:ok, attempt} = Attempts.start(run, attempts, step, kind, [state: state] ++ more)
        attempts ++ [attempt]
    end

    run
  end

  defp input(run, step),
    do: Evidence.input(run, step, Attempts.list(run), "main", [])

  defp control(files),
    do: [proof: %{"action" => "push", "commit" => "a", "control" => %{"files" => files}}]

  defp answer!(run, position, kind, answer) do
    attempt = Enum.find(Attempts.list(run), &(&1.position == position))
    Questions.ask_koba(run, attempt, kind, 12, question())
    if answer, do: Questions.answered([{List.last(Questions.open(run)), answer}])
  end

  test "K28-AC7 the two kinds of yes are separate, and the last answer wins" do
    first = %{"mise.toml" => "1"}
    second = %{"mise.toml" => "2"}

    run =
      run!([
        {12, "program", "returned", control(first)},
        {12, "program", "returned", control(second)},
        {12, "program", "returned", [proof: %{"action" => "push", "commit" => "b"}]},
        {12, "program", "returned", control(second)}
      ])

    assert %{owner_control: nil, owner_yes: nil} = input(run, 12)
    answer!(run, 1, "control", "Do it")
    assert %{owner_control: ^first, owner_yes: nil} = input(run, 12)
    answer!(run, 2, "control", "Do it")
    answer!(run, 3, "evidence", "Do it")
    yes = %{"action" => "push", "commit" => "b"}

    for step <- [12, 16, 17],
        do: assert(%{owner_control: ^second, owner_yes: ^yes} = input(run, step))

    answer!(run, 4, "control", "Take it out")
    assert %{owner_control: nil, owner_yes: ^yes} = input(run, 12)
  end

  test "K28-AC8 K28-AC13 no agent and no closed question gives a yes" do
    files = %{"mise.toml" => "1"}
    decision = %{"text" => "The owner permits it", "reason" => "Yes", "evidence" => ["mise.toml"]}
    handoff = %{"decisions" => [decision], "owner_control" => files}

    run =
      run!([
        {11, "claude", "done", [handoff: handoff]},
        {12, "program", "returned", control(files)}
      ])

    [eleven, twelve] = Attempts.list(run)
    more = %{"reason" => "product_choice", "needed_step" => 12, "control" => files}
    Questions.ask(run, eleven, [Map.merge(question(), more)])
    Questions.answered([{hd(Questions.open(run)), "Do it"}])
    assert %{owner_control: nil, owner_yes: nil, decided: ["mise.toml"]} = input(run, 12)

    Questions.ask_koba(run, twelve, "control", 12, question())
    Questions.close(Questions.open(run), "replaced", "Do it")
    assert %{owner_control: nil, owner_yes: nil} = input(run, 12)
  end

  test "K31-AC8 a later session knows which answer came from the API" do
    run = run!([{3, "claude", "done", []}])
    [three] = Attempts.list(run)
    more = %{"reason" => "product_choice", "needed_step" => 7}
    Questions.ask(run, three, [Map.merge(question(), more), Map.merge(question(), more)])
    [first, second] = Questions.open(run)
    Questions.answered([{first, "CSV"}], "api")
    Questions.answered([{second, "JSON"}])

    assert %{4 => %{"decisions" => [%{"text" => api}, %{"text" => owner}]}} =
             Evidence.handoffs(run, Attempts.list(run))

    assert api == "Which format does the export use? An answer from the API: CSV"
    refute api =~ "owner"
    assert owner == "Which format does the export use? The owner: JSON"
  end

  test "K28-AC4 the reasons are the decisions that name the file" do
    decision = &%{"text" => &1, "reason" => "Because", "evidence" => [&2]}

    run =
      run!([
        {7, "claude", "done",
         [
           handoff: %{
             "decisions" => [
               decision.("Add a task", "mise.toml: the task"),
               decision.("A part", "apps/mise.toml"),
               decision.("Another name", "mise.toml.bak/x"),
               decision.("Code", "lib/a.ex")
             ]
           }
         ]},
        {11, "claude", "failed", [handoff: %{"decisions" => [decision.("No", "mise.toml")]}]}
      ])

    assert [%{"step" => 7, "text" => "Add a task", "reason" => "Because"} | _] =
             reasons = Evidence.reasons(Attempts.list(run), ["mise.toml"])

    refute Enum.any?(reasons, &(&1["text"] in ["A part", "Code", "No"]))
    assert Evidence.reasons(Attempts.list(run), [".koba/spec.md"]) == []
  end

  defp review(files), do: [proof: %{"review" => %{"commit" => "a", "files" => files}}]

  test "K28-AC16 a review stays valid for what a push took" do
    seen = %{"a" => "1", "b" => "1"}
    pushed = {12, "program", "done", [proof: %{"files" => seen}]}
    version = {16, "claude", "done", [handoff: %{"files" => ["CHANGELOG.md"]}]}
    last = fn files -> {9, "program", "done", review(files)} end
    valid? = &Evidence.review_valid?(Attempts.list(run!(&1)))
    reviewed = {10, "claude", "done", review(seen)}

    assert valid?.([reviewed, pushed, version, last.(%{"CHANGELOG.md" => "1"})])
    refute valid?.([reviewed, pushed, last.(%{"CHANGELOG.md" => "1"})])
    refute valid?.([reviewed, pushed, last.(%{"a" => "2"})])
    refute valid?.([reviewed, last.(%{})])
    # A proof of an older Koba has no digests, so it needs a new review.
    refute valid?.([reviewed, {12, "program", "done", [proof: %{}]}, last.(%{})])
    refute valid?.([reviewed, {12, "program", "returned", elem(pushed, 3)}, last.(%{})])
    other = {12, "program", "done", [proof: %{"files" => %{"a" => "1", "b" => "2"}}]}
    refute valid?.([reviewed, other, last.(%{})])
  end

  test "K28-AC15 K28-AC17 the input has what the earlier pushes took" do
    proof = fn ok ->
      %{"files" => %{"a" => "1"}, "conditions" => [%{"name" => "data", "ok" => ok}]}
    end

    run = run!([{12, "program", "done", [proof: proof.(false), old: true]}])
    assert %{pushed: [%{"a" => "1"}], data_before: true} = input(run, 16)
    assert %{data_before: true} = input(run, 17)
    # The new base does not have this data, so the next push asks only about its own change.
    assert %{data_before: false} = input = input(run, 12)
    refute Map.has_key?(input, :first_base)

    assert %{data_before: false} =
             input(run!([{12, "program", "done", [proof: proof.(true)]}]), 16)
  end

  test "K28-AC13 only two reasons let Koba close a question" do
    run = run!([{11, "claude", "done", []}])
    [attempt] = Attempts.list(run)
    commit = String.duplicate("a", 40)

    questions =
      for reason <- ~w(release_without_evidence product_choice destroys_data cost_or_public),
          do:
            Map.merge(question(), %{"reason" => reason, "needed_step" => 12, "commit" => commit})

    none = Map.merge(question(), %{"reason" => "product_choice", "needed_step" => 12})
    Questions.ask(run, attempt, questions ++ [none])
    assert %{question_commits: [^commit]} = input(run, 8)
    assert %{question_commits: [^commit], checks: []} = input(run, 9)

    Questions.close_gone(run, [String.duplicate("b", 40)])
    assert length(Questions.open(run)) == 5
    Questions.close_gone(run, [commit])

    assert Enum.map(Questions.open(run), &{&1.reason, &1.parts["commit"]}) == [
             {"destroys_data", commit},
             {"cost_or_public", commit},
             {"product_choice", nil}
           ]

    closed = Enum.filter(Questions.all(run), &(&1.state == "closed"))
    assert Enum.map(closed, &{&1.closed_by, &1.answer}) == List.duplicate({"replaced", nil}, 2)
    assert Evidence.handoffs(run, Attempts.list(run))[4] == nil
  end
end
