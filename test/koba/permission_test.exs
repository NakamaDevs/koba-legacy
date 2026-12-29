defmodule Koba.PermissionTest do
  @moduledoc "What an answer from the API can never permit. See `docs/specs/k31-act-from-outside.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture, only: [agents!: 0, question: 0, wait_until: 1]
  import Koba.ApiFixture, only: [run!: 3, ask!: 2]

  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempt, Attempts, Outcome, Permission, Question, Questions, Server}

  setup do
    agents!()
    :ok
  end

  defp waits!(number, tries \\ [{7, "claude", "done", []}]),
    do: run!(number, [mode: "steps", state: "waits"], tries)

  defp koba!(run, kind),
    do: Questions.ask_koba(run, List.last(Attempts.list(run)), kind, 12, question())

  defp only(run) do
    [question] = Questions.all(run)
    question
  end

  test "K31-AC6 the function that saves an answer from the API refuses each other question" do
    kinds =
      ~w(koba:owner koba:evidence koba:control koba:new release_without_evidence) ++
        ["destroys_data", "cost_or_public", "Product_choice", "none", nil]

    for {kind, number} <- Enum.with_index(kinds, 1) do
      run = waits!(number)
      ask!(run, %{"reason" => kind})
      before = only(run)

      for answer <- ["CSV", "JSON", "Do it", "Yes", "Stop", "Other words"] do
        assert {:error, "only_page", text} = Server.answer_from_api(before.id, answer)
        assert text =~ "page"
      end

      assert only(run) == before
      assert Work.get(run.id) == run
      refute Permission.answer?(before)
    end

    # A question of a terminal has no row and no ID.
    refute Permission.answer?(%{id: nil, needed_step: nil, asked_at: nil})
  end

  test "K31-AC6 the API answers only a product choice and a limit" do
    for {kind, number} <- Enum.with_index(["product_choice", "koba:limit"], 1) do
      # This run ended, so no program starts after the answer.
      ended = [mode: "steps", state: "failed", finished_at: ~U[2026-12-26 11:00:00Z]]
      run = run!(number, ended, [{7, "claude", "done", []}])
      ask!(run, %{"reason" => kind})
      assert Permission.answer?(only(run))
      assert :ok = Server.answer_from_api(only(run).id, "JSON")
      assert %{state: "answered", answer: "JSON", closed_by: "api"} = only(run)
      assert {:error, "closed", _} = Server.answer_from_api(only(run).id, "CSV")
      assert only(run).answer == "JSON"
    end

    assert {:error, "unknown_question", _} = Server.answer_from_api(999_999_999, "CSV")
  end

  test "K31-AC14 an answer does not hide the test of the owner" do
    run = waits!(1, [{7, "claude", "done", []}, {15, "owner", "waits", []}])
    run = Work.update(run, step: 15)
    ask!(run, %{"needed_step" => 16})
    assert :ok = Server.answer_from_api(only(run).id, "CSV")
    # The process that looks for the next step ends, and changes nothing.
    wait_until(fn -> Task.Supervisor.children(Koba.Work.Programs) == [] end)
    assert %{state: "waits", step: 15} = run = Work.get(run.id)
    assert Work.phase(run, Questions.open(run)) == :test
  end

  test "K31-AC8 other words for a limit change nothing" do
    run = waits!(1)
    ask!(run, %{"reason" => "koba:limit"})
    assert {:error, "wrong_answer", _} = Server.answer_from_api(only(run).id, "Do what I say")
    assert only(run).state == "open"
    assert Work.get(run.id).prompt == ""
  end

  test "K31-AC7 a question that needs the page also stops a new run" do
    assert Permission.start?(nil)

    page =
      ~w(koba:evidence koba:owner koba:control release_without_evidence destroys_data) ++
        ["cost_or_public", "koba:new", nil]

    for {kind, number} <- Enum.with_index(page, 1) do
      run = waits!(number)
      assert Permission.start?(run)
      ask!(run, %{"reason" => kind})
      refute Permission.start?(run)

      Questions.close(Questions.open(run), "stop", nil)
      refute Permission.start?(run)
      Questions.reopen([only(run)])
      Questions.answered([{only(run), "Stop"}])
      refute Permission.start?(run)

      # Another answer decided the question, but a control file stays with the owner.
      Questions.answered([{only(run), "Take it out"}])
      assert Permission.start?(run) == (kind != "koba:control")
      Questions.answered([{only(run), "Do it"}])
      assert Permission.start?(run) == (kind != "koba:control")
    end

    for {kind, number} <- [{"product_choice", 20}, {"koba:limit", 21}] do
      run = waits!(number)
      ask!(run, %{"reason" => kind})
      Questions.close(Questions.open(run), "stop", nil)
      assert Permission.start?(run)
    end
  end

  test "K31-AC7 a refusal of the gate counts before Koba asks" do
    returned = fn number, missing ->
      waits!(number, [{12, "program", "returned", [proof: %{"missing" => [missing]}]}])
    end

    refute Permission.start?(returned.(1, %{"name" => "control", "text" => "mise.toml"}))
    # The gate gives a text for each condition, and Koba joins the texts for the agent (#79).
    refute Permission.start?(
             returned.(2, %{"name" => "data", "step" => nil, "text" => "No data"})
           )

    # A step can make this evidence.
    assert Permission.start?(
             returned.(3, %{"name" => "criteria", "step" => 7, "text" => "No evidence for T1"})
           )
  end

  test "K31-AC7 a stop hides the result of the gate, so the page decides" do
    tried = fn number, tries -> waits!(number, tries) end
    status = &[proof: %{"status" => &1}]

    for {step, number} <- Enum.with_index([12, 16, 17], 1),
        state <- ~w(starting working waits stopped failed) do
      refute Permission.start?(tried.(number * 100, [{step, "program", state, []}])), state
      Repo.delete_all(Koba.Work.Run)
    end

    # Koba ended this one, and did not read its result.
    refute Permission.start?(tried.(1, [{12, "program", "failed", [proof: %{"stuck" => true}]}]))

    # A page can send the run back before Koba reads the refusal. The next action of the run tells it.
    back = [{12, "program", "stopped", [old: true]}, {7, "claude", "stopped", []}]
    refute Permission.start?(tried.(2, back))
    assert Permission.start?(tried.(3, back ++ [{12, "program", "done", status.(0)}]))

    # The gate did not refuse these, or they do not ask it.
    assert Permission.start?(tried.(4, [{12, "program", "failed", status.(1)}]))
    assert Permission.start?(tried.(5, [{9, "program", "stopped", []}]))
    assert Permission.start?(tried.(6, [{16, "claude", "stopped", []}]))

    # The owner answered the question about this refusal, and the run went on.
    refused = [proof: %{"missing" => [%{"name" => "data", "step" => nil}]}]
    run = tried.(7, [{12, "program", "returned", refused}])
    koba!(run, "evidence")
    Questions.answered([{only(run), "Do it"}])
    assert Permission.start?(run)
  end

  test "K31-AC7 a limit about an action without a result does not hide it" do
    stuck = [{12, "program", "failed", [proof: %{"stuck" => true}]}]
    unread = [{12, "program", "failed", []}]
    refused = [proof: %{"missing" => [%{"name" => "control", "step" => nil}]}]

    # Koba asks a limit after two attempts that hang, or after four without a result.
    cases = [
      {stuck ++ stuck, false},
      {List.duplicate(hd(unread), 4), false},
      {[{12, "program", "returned", refused}], false},
      # Status 10 is not a result, because the program runs again.
      {[{12, "program", "failed", [proof: %{"stuck" => true, "status" => 10}]}], false},
      # Koba read this result, and the gate did not refuse the action.
      {stuck ++ [{12, "program", "failed", [proof: %{"stuck" => true, "status" => 1}]}], true}
    ]

    for {{tries, start?}, number} <- Enum.with_index(cases, 1) do
      run = waits!(number, tries)
      koba!(run, "limit")
      assert %{reason: "koba:limit", state: "open"} = only(run)
      assert Permission.start?(run) == start?

      Questions.close(Questions.open(run), "stop", nil)
      assert Permission.start?(run) == start?
      Questions.reopen([only(run)])

      # The API can give each of these answers.
      for answer <- ["Stop", "Go on"] do
        Questions.answered([{only(run), answer}], "api")
        assert %{answer: ^answer, closed_by: "api"} = only(run)
        assert Permission.start?(run) == start?
      end
    end
  end

  test "K31-AC7 a question that Koba asks again counts" do
    run = waits!(1)
    koba!(run, "evidence")
    refute Permission.start?(run)
  end

  # These tables are also in decision 11 of the spec, and a test compares them.
  @actions """
  | State of the action | Decision of the gate | Status | The API can start |
  |---|---|---|---|
  | `starting`, `working`, `waits`, `stopped` | each | each | No |
  | `changes_needed`, `not_needed`, a new one | each | each | No |
  | `done`, `nothing_to_do`, `base`, `handed_over` | each | each | Yes |
  | `failed` | `failed` | 1 to 9, 11 to 255 | Yes |
  | `failed` | `failed` | 0, 10, none | No |
  | `failed` | `done`, none | 1, 13 | Yes |
  | `failed` | `done`, none | 0, 2 to 12, 14 to 255, none | No |
  | `failed` | `started`, `missing`, a new one | each | No |
  """
  @refusals """
  | What is missing | What comes after the refusal | The API can start |
  |---|---|---|
  | A control file | Nothing | No |
  | A control file | Another attempt | No |
  | A control file | A decision of the owner | No |
  | A condition without a step | Nothing | No |
  | A condition without a step | Another attempt | No |
  | A condition without a step | A decision of the owner | Yes |
  | A condition with a step, and one without | Nothing | No |
  | A condition with a step, and one without | Another attempt | No |
  | A condition with a step, and one without | A decision of the owner | Yes |
  | Only conditions with a step | Nothing | Yes |
  | Only conditions with a step | Another attempt | Yes |
  | Only conditions with a step | A decision of the owner | Yes |
  | The same condition with a step again | Nothing | No |
  | The same condition with a step again | Another attempt | Yes |
  | The same condition with a step again | A decision of the owner | Yes |
  | Koba does not know it | Nothing | No |
  | Koba does not know it | Another attempt | No |
  | Koba does not know it | A decision of the owner | No |
  """
  @endings """
  | Reason of the question | How it ended | The API can start |
  |---|---|---|
  | `product_choice`, `koba:limit` | each | Yes |
  | `koba:control` | each | No |
  | `koba:evidence`, `koba:owner`, a new one, none | open, `stop`, `agent`, `api`, "Stop", a new one | No |
  | `koba:evidence`, `koba:owner`, a new one, none | `answer`, `message`, `terminal`, `replaced` | Yes |
  | `release_without_evidence`, `destroys_data`, `cost_or_public` | open, `stop`, `agent`, `api`, "Stop", a new one | No |
  | `release_without_evidence`, `destroys_data`, `cost_or_public` | `answer`, `message`, `terminal`, `replaced` | Yes |
  """
  @moments """
  | When the stop comes | What Koba has | The API can start |
  |---|---|---|
  | Before the first action | No action | Yes |
  | During the action | `stopped` | No |
  | After the action, and before Koba read its result | `stopped` | No |
  | After Koba read the result, and before a question | The result | As in tables 1 and 2 |
  | After the question | The result and the question | As in tables 1, 2, and 3 |
  """
  @states ~w(starting working waits stopped done nothing_to_do changes_needed not_needed) ++
            ~w(failed returned base handed_over new)
  @decisions ["failed", "done", "started", "missing", "new", nil]
  @statuses [nil | Enum.to_list(0..255)]
  @reasons ~w(product_choice koba:limit koba:control koba:evidence koba:owner new) ++
             ~w(release_without_evidence destroys_data cost_or_public) ++ [nil]
  @ends ~w(open stop agent api Stop new answer message terminal replaced)
  @afters ["Nothing", "Another attempt", "A decision of the owner"]
  @control %{"name" => "control", "step" => nil, "text" => "mise.toml"}
  @data %{"name" => "data", "step" => nil, "text" => "It destroys data"}
  @criteria %{"name" => "criteria", "step" => 7, "text" => "No evidence"}
  @missing %{
    "A control file" => [@control, @criteria],
    "A condition without a step" => [@data],
    "A condition with a step, and one without" => [@criteria, @data],
    "Only conditions with a step" => [@criteria],
    "The same condition with a step again" => [@criteria],
    "Koba does not know it" => nil
  }

  test "K31-AC7 the spec has the same tables" do
    spec = File.read!("docs/specs/k31-act-from-outside.md")
    for table <- [@actions, @refusals, @endings, @moments], do: assert(spec =~ table)
  end

  test "K31-AC7 each state of an action has an answer" do
    rows = rows(@actions, [@states, @decisions, @statuses])

    wrong =
      for state <- @states -- ["returned"],
          decision <- @decisions,
          status <- @statuses,
          start? = {answer(rows, [state, decision, status])},
          step <- [12, 16, 17],
          stuck <- [%{}, %{"stuck" => true}],
          proof = Map.merge(stuck, given(%{"result" => decision, "status" => status})),
          {Permission.start?([attempt(1, step, state, proof)], [])} != start?,
          do: {step, state, proof}

    assert wrong == []

    # Without a proof, there is no decision and no status.
    for state <- @states -- ["returned"] do
      start? = Permission.start?([attempt(1, 12, state, nil)], [])
      assert start? == answer(rows, [state, nil, nil]), state
    end
  end

  test "K31-AC7 each refusal of the gate has an answer" do
    rows = rows(@refusals, [Map.keys(@missing), @afters])

    for missing <- Map.keys(@missing), later <- @afters, step <- [12, 16, 17] do
      {attempts, questions} = refused(missing, later, step)
      start? = answer(rows, [missing, later])
      assert Permission.start?(attempts, questions) == start?, "#{step}: #{missing}, #{later}"
    end

    for proof <- [nil, %{}, %{"missing" => []}, %{"missing" => [%{}]}],
        do: refute(Permission.start?([attempt(1, 12, "returned", proof)], []))
  end

  test "K31-AC7 each question has an answer, together with each action" do
    endings = rows(@endings, [@reasons, @ends])
    actions = rows(@actions, [@states, @decisions, @statuses])
    refusals = rows(@refusals, [Map.keys(@missing), @afters])

    results =
      for state <- @states -- ["returned"],
          decision <- @decisions,
          status <- [nil, 0, 1, 3, 4, 10, 11, 12, 13, 20, 143, 255] do
        proof = given(%{"result" => decision, "status" => status})
        {[attempt(1, 12, state, proof)], [], answer(actions, [state, decision, status])}
      end

    returned =
      for missing <- Map.keys(@missing), later <- @afters do
        {attempts, questions} = refused(missing, later, 12)
        {attempts, questions, answer(refusals, [missing, later])}
      end

    # Table 4: before the first action, and then during it, after it, and after a question.
    before = [{[], [], true}, {[%{attempt(1, 11, "stopped", nil) | kind: "claude"}], [], true}]

    asked =
      for reason <- @reasons,
          ending <- @ends,
          do: {question(reason, ending, "another attempt"), answer(endings, [reason, ending])}

    wrong =
      for {attempts, questions, start?} <- before ++ results ++ returned,
          {question, permits?} <- asked,
          Permission.start?(attempts, questions ++ [question]) != (start? and permits?),
          do: {question.reason, question.closed_by, attempts}

    assert wrong == []
  end

  test "K31-AC7 only a decision of the owner about this refusal counts" do
    refused = [attempt(1, 12, "returned", %{"missing" => [@data]})]
    assert Permission.start?(refused, [question("koba:evidence", "answer", 1)])
    refute Permission.start?(refused, [question("koba:evidence", "answer", 2)])

    for reason <- @reasons -- ["koba:evidence"],
        do: refute(Permission.start?(refused, [question(reason, "answer", 1)]))
  end

  test "K31-AC7 each status of program.pl, as Koba reads it" do
    gates = [
      {nil, [0, 1, 11, 12, 13, 20]},
      # The gate permitted the action.
      {%{result: "done"}, [0, 1, 11, 12, 13, 20]},
      {%{result: "failed"}, Enum.to_list(0..255) -- [10]},
      {%{result: "missing", missing: [@criteria]}, Enum.to_list(0..255)},
      {%{result: "missing", missing: [@control]}, []}
    ]

    for {gate, good} <- gates, status <- 0..255 do
      result = %{status: status, handoff: %{result: "done", summary: "The end"}}
      result = if gate, do: Map.put(result, :proof, gate), else: result
      line = Jason.encode!(%{event: "program", at: 1, result: result}) <> "\n"
      action = attempt(1, 12, "working", nil)
      {changes, nil} = Outcome.read(line, action)
      about = "#{status}, #{inspect(gate)}, #{changes.state}"
      assert Permission.start?([struct!(action, changes)], []) == status in good, about

      # A stop before the read has none of it.
      refute Permission.start?([%{action | state: "stopped"}], [])
    end

    # The program ended, and Koba got no result.
    refute Permission.start?([struct!(attempt(1, 12, "working", nil), Outcome.failed("No"))], [])
  end

  test "K31-AC7 the last action of each step counts" do
    done = &attempt(&1, &2, "done", %{"status" => 0})
    stopped = &attempt(&1, &2, "stopped", nil)

    # A later step does not say how an earlier action ended.
    for {first, second} <- [{12, 16}, {12, 17}, {16, 17}] do
      refute Permission.start?([stopped.(1, first), done.(2, second)], [])
      refute Permission.start?([done.(1, first), stopped.(2, second)], [])
      assert Permission.start?([done.(1, first), done.(2, second)], [])
    end

    assert Permission.start?([stopped.(1, 12), done.(2, 12)], [])
    refute Permission.start?([done.(1, 12), stopped.(2, 12)], [])
    refute Permission.start?([%{stopped.(1, 12) | old: true}], [])

    # A session is not an action, and another step does not act. A new kind counts as an action.
    for kind <- ~w(claude fix owner),
        do: assert(Permission.start?([%{stopped.(1, 16) | kind: kind}], []))

    assert Permission.start?([stopped.(1, 9)], [])
    refute Permission.start?([%{stopped.(1, 16) | kind: "new"}], [])
  end

  # The lines of a table: the values of each column, and if the API can start.
  defp rows(table, columns) do
    for line <- table |> String.split("\n", trim: true) |> Enum.drop(2) do
      {cells, [start]} =
        line |> String.split("|", trim: true) |> Enum.map(&String.trim/1) |> Enum.split(-1)

      {Enum.zip_with(cells, columns, &values/2),
       Map.fetch!(%{"Yes" => true, "No" => false}, start)}
    end
  end

  defp values("each", all), do: all

  defp values(cell, all) do
    # A name of table 2 can have a comma.
    names = if cell in all, do: [cell], else: String.split(cell, ", ")
    values = Enum.flat_map(names, &value/1)
    assert values -- all == []
    values
  end

  defp value("none"), do: [nil]
  defp value("a new one"), do: ["new"]

  defp value(text) do
    case Regex.run(~r/\A(\d+)(?: to (\d+))?\z/, text) do
      [_, one] -> [String.to_integer(one)]
      [_, first, last] -> Enum.to_list(String.to_integer(first)..String.to_integer(last))
      nil -> [String.replace(text, ~r/[`"]/, "")]
    end
  end

  # Each combination is in exactly one line.
  defp answer(rows, values) do
    found =
      for {cells, start?} <- rows,
          Enum.zip_with(values, cells, &(&1 in &2)) |> Enum.all?(),
          do: start?

    assert [start?] = found, inspect(values)
    start?
  end

  defp given(map), do: Map.reject(map, &(elem(&1, 1) == nil))

  defp attempt(position, step, state, proof) do
    %Attempt{
      id: position,
      position: position,
      step: step,
      kind: "program",
      state: state,
      proof: proof
    }
  end

  defp refused(missing, later, step) do
    # The digests of the files are the same, so Koba would ask the owner after the second refusal.
    proof = given(%{"files" => %{"lib/a.ex" => "1"}, "missing" => @missing[missing]})
    again = if missing =~ "again", do: [attempt(1, step, "returned", proof)], else: []
    attempts = again ++ [attempt(length(again) + 1, step, "returned", proof)]
    id = length(attempts)
    next = %{attempt(id + 1, 7, "stopped", nil) | kind: "claude"}

    case later do
      "Nothing" -> {attempts, []}
      "Another attempt" -> {attempts ++ [next], []}
      "A decision of the owner" -> {attempts, [question("koba:evidence", "answer", id)]}
    end
  end

  defp question(reason, ending, attempt) do
    fields =
      case ending do
        "open" -> [state: "open"]
        "Stop" -> [state: "answered", closed_by: "answer", answer: "Stop"]
        by when by in ~w(answer api) -> [state: "answered", closed_by: by, answer: "Do it"]
        by -> [state: "closed", closed_by: by]
      end

    struct!(%Question{reason: reason, attempt_id: attempt}, fields)
  end
end
