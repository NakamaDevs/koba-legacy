defmodule Koba.PermissionTest do
  @moduledoc "What an answer from the API can never permit. See `docs/specs/k31-act-from-outside.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture, only: [agents!: 0, question: 0, wait_until: 1]
  import Koba.ApiFixture, only: [run!: 3, ask!: 2]

  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempts, Permission, Questions, Server}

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
    refute Permission.start?(returned.(2, %{"name" => "data", "step" => nil}))
    # A step can make this evidence.
    assert Permission.start?(returned.(3, %{"name" => "criteria", "step" => 7}))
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
end
