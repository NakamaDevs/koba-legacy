defmodule Koba.ScopeTest do
  @moduledoc "A run covers all criteria of its ticket. See `docs/specs/k90-one-true-state.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture

  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempts, Evidence, Questions, Run, Scope}

  @moduletag timeout: 120_000
  @body "## Criteria\n\n- [ ] The page shows it\n- [x] The server shows it\n"

  defp ticket!(body) do
    before = Application.get_env(:koba, :read_ticket)

    Application.put_env(:koba, :read_ticket, fn _, _, _ ->
      if body == :error,
        do: {:error, :timeout},
        else: {:ok, %{title: "Search", body: body, comments: []}}
    end)

    on_exit(fn ->
      if before,
        do: Application.put_env(:koba, :read_ticket, before),
        else: Application.delete_env(:koba, :read_ticket)
    end)
  end

  defp run!(fields \\ %{}) do
    now = DateTime.utc_now(:second)

    Repo.insert!(
      struct!(
        %Run{
          id: Ecto.UUID.generate(),
          repository: "example/repo",
          number: "7",
          title: "Search",
          place: "headless",
          mode: "steps",
          clone: "/synthetic",
          folder: ".worktrees/GH-7-search",
          branch: "feat/GH-7-search",
          started_at: now,
          changed_at: now
        },
        fields
      )
    )
  end

  defp attempts!(run, list) do
    for {step, handoff, proof} <- list, reduce: [] do
      attempts ->
        handoff = Map.merge(%{"result" => "done", "summary" => "Good."}, handoff)
        fields = [state: "done", handoff: handoff, proof: proof]
        {:ok, attempt} = Attempts.start(run, attempts, step, "claude", fields)
        attempts ++ [attempt]
    end
  end

  @triage %{
    "criteria" => [
      %{"id" => "T1", "when" => "now"},
      %{"id" => "T2", "when" => "after the release", "reason" => "Only the server shows it"}
    ]
  }
  @spec_part %{
    "criteria" => [
      %{"id" => "K1-AC1", "text" => "The page", "covers" => ["T1"]},
      %{"id" => "K1-AC2", "text" => "The server", "covers" => ["T2"]}
    ]
  }
  @pushed %{
    "action" => "koba:push-main",
    "result" => "done",
    "conditions" => [
      %{
        "name" => "criteria",
        "ok" => true,
        "evidence" => [%{"criterion" => "K1-AC1", "evidence" => "test/page_test.exs"}]
      }
    ]
  }
  @seen %{"evidence" => [%{"criterion" => "T2", "checked" => "The server shows it"}]}

  describe "the list" do
    test "K55-AC3 K55-AC17 it is from the ticket, and the message of step 2 names each one" do
      ticket!(@body)
      run = run!(%{prompt: "Build only part 1"}) |> Scope.start(2, [])
      assert Enum.map(run.criteria, & &1["id"]) == ["T1", "T2"]
      assert Repo.get(Run, run.id).criteria == run.criteria

      words = Scope.words(run, 2, [])
      assert words =~ "T1: The page shows it" and words =~ "T2: The server shows it"
      assert words =~ "No words of the owner in this message make the scope smaller"
    end

    test "an older run in its middle gets no list, and a start at a later step does" do
      ticket!(@body)
      run = run!()
      attempts = attempts!(run, [{1, %{}, nil}, {2, %{}, nil}, {3, %{}, nil}])
      assert Scope.start(run, 5, attempts).criteria == nil
      assert Scope.gaps(run, attempts) == nil
      assert Scope.start(run, 7, []).criteria != nil
    end

    test "K55-AC3 what Triage or the spec leaves out" do
      ticket!(@body)
      run = run!() |> Scope.start(2, [])
      one = attempts!(run, [{2, %{"criteria" => [%{"id" => "T1", "when" => "now"}]}, nil}])

      assert {2, true, [%{"id" => "T2", "reason" => "Triage did not name it"}]} =
               Scope.gaps(run, one)

      assert Scope.words(run, 2, one) =~ "T2 The server shows it: Triage did not name it"

      never = %{"id" => "T2", "when" => "not possible", "reason" => "No person can see it"}
      two = [%{hd(one) | handoff: %{"criteria" => [%{"id" => "T1", "when" => "now"}, never]}}]

      assert {2, false, [%{"id" => "T2", "reason" => "No person can see it"}]} =
               Scope.gaps(run, two)

      run = run!(%{number: "8", criteria: run.criteria})
      spec = %{"criteria" => [%{"id" => "K1-AC1", "text" => "The page", "covers" => ["T1"]}]}
      three = attempts!(run, [{2, @triage, nil}, {3, spec, nil}])
      assert {3, true, [%{"id" => "T2"}]} = Scope.gaps(run, three)
    end

    test "K55-AC3 a ticket that Koba cannot read, or with more than 40 criteria, asks" do
      ticket!(:error)
      run = run!() |> Scope.start(2, [])
      attempts = attempts!(run, [{2, %{}, nil}])

      assert {2, true, [%{"reason" => "Koba could not read the ticket" <> _}]} =
               Scope.gaps(run, attempts)

      ticket!("## Criteria\n" <> Enum.map_join(1..41, "\n", &"- Point #{&1}"))
      run = Scope.start(run, 2, attempts)

      assert {2, false, [%{"reason" => "The ticket has 41 criteria" <> _}]} =
               Scope.gaps(run, attempts)
    end
  end

  describe "the end" do
    setup do
      ticket!(@body)
      run = run!() |> Scope.start(2, [])
      %{run: run, before: [{2, @triage, nil}, {3, @spec_part, nil}, {12, %{}, @pushed}]}
    end

    test "K55-AC4 each criterion has its proof", %{run: run, before: before} do
      attempts = attempts!(run, before ++ [{19, @seen, nil}])
      assert {run, nil} = Scope.finish(run, attempts)
      assert run.left_open == []

      assert run.proofs == %{
               "T1" => "test/page_test.exs",
               "T2" => "Step 19 on the real system: The server shows it"
             }

      assert Work.phase(%{run | state: "waits", step: 20}, []) == :done
    end

    test "K55-AC18 without a look at the released system it stays open", %{
      run: run,
      before: before
    } do
      note = %{"evidence" => [%{"text" => "The server is good"}]}
      attempts = attempts!(run, before ++ [{19, note, nil}])
      {run, nil} = Scope.finish(run, attempts)
      assert [%{"id" => "T2", "reason" => "It needs the released system" <> _}] = run.left_open
      assert Work.phase(%{run | state: "waits", step: 20}, []) == :open
      assert Scope.words(run, 19, attempts) =~ "T2: The server shows it"

      # The check before the push does not ask for it.
      input = Evidence.input(%{run | step: 12}, 12, attempts, "main", [])
      assert Enum.map(input.criteria, & &1["id"]) == ["K1-AC1"]
      assert Enum.map(input.after_release, & &1["id"]) == ["T2"]
    end

    test "K55-AC4 an action without the evidence proves nothing", %{run: run, before: before} do
      missing = %{"name" => "criteria", "ok" => false, "text" => "No evidence for K1-AC1"}
      proof = %{@pushed | "conditions" => [missing]}

      attempts =
        attempts!(run, List.replace_at(before, 2, {12, %{}, proof}) ++ [{19, @seen, nil}])

      assert {%{left_open: [%{"id" => "T1"}]}, nil} = Scope.finish(run, attempts)
    end

    test "K55-AC21 a criterion that came later is open", %{run: run, before: before} do
      attempts = attempts!(run, before ++ [{19, @seen, nil}])
      ticket!(@body <> "- [x] The phone shows it\n")
      {run, nil} = Scope.finish(run, attempts)

      assert run.left_open == [
               %{
                 "id" => nil,
                 "text" => "The phone shows it",
                 "reason" => "It came after the start"
               }
             ]
    end

    test "K55-AC21 a read that fails keeps the list of the start, and says so", context do
      attempts = attempts!(context.run, context.before)
      ticket!(:error)
      {run, problem} = Scope.finish(context.run, attempts)
      assert Enum.map(run.left_open, & &1["id"]) == ["T2"]
      assert problem =~ "Koba could not read the ticket again"
    end
  end

  describe "with an agent" do
    setup do
      root = agents!()
      ticket!(@body)
      %{root: root}
    end

    defp start!(text) do
      ticket = %{
        repository: "example/repo",
        number: 7,
        title: "Search",
        url: "https://example.test/7",
        work: [],
        parts: [],
        step: nil
      }

      {:ok, run} = Work.start_steps(ticket, %{"place" => "headless", "text" => text})
      run
    end

    defp handoff!(root, step, changes) do
      handoff = Map.merge(%{result: "done", summary: "Good."}, changes)
      File.write!(Path.join(root, "handoff.#{step}"), Jason.encode!(handoff))
    end

    test "K55-AC3 K55-AC17 Triage leaves one out two times, and step 3 does not start", %{
      root: root
    } do
      handoff!(root, 2, %{criteria: [%{id: "T1", when: "now"}]})
      run = start!("Build only part 1")
      run = wait_for(run.id, &(&1.state == "waits"))

      assert for(a <- Attempts.list(run), do: a.step) == [1, 2, 2]
      assert read(root, "prompt.2") =~ "T2 The server shows it: Triage did not name it"
      assert [question] = Questions.open(run)
      assert question.reason == "koba:scope"
      assert Enum.map(question.parts["answers"], & &1["name"]) == ["Check again", "Stop"]

      assert question.parts["scope"] == [
               %{
                 "id" => "T2",
                 "text" => "The server shows it",
                 "reason" => "Triage did not name it"
               }
             ]

      # The worktree has no change, and the choice of a later step does not go around the question.
      folder = Path.join([root, "workspace/repo", run.folder])
      assert Koba.GitFixture.git!(folder, ["status", "--porcelain"]) == ""

      # The owner corrects the ticket, and Koba reads it again.
      ticket!("## Criteria\n- [ ] The page shows it")
      handoff!(root, 3, %{criteria: [%{id: "K1-AC1", text: "A", covers: ["T1"]}], files: []})
      File.write!(Path.join(root, "hold"), "")
      :ok = Work.answer(question.id, "Check again")
      wait_until(fn -> read(root, "claude.steps") =~ "2\n2\n2" end)
      assert length(Work.get(run.id).criteria) == 1
      File.rm!(Path.join(root, "hold"))
      wait_until(fn -> read(root, "claude.steps") =~ "3\n" end)
      :ok = Work.stop(Work.get(run.id))
    end

    test "K55-AC3 a criterion that is not possible asks at once, and a later step does not start",
         %{
           root: root
         } do
      never = %{id: "T2", when: "not possible", reason: "No person can see it"}
      handoff!(root, 2, %{criteria: [%{id: "T1", when: "now"}, never]})
      run = wait_for(start!("").id, &(&1.state == "waits"))
      assert for(a <- Attempts.list(run), do: a.step) == [1, 2]

      assert [%{parts: %{"scope" => [%{"reason" => "No person can see it"}]}}] =
               Questions.open(run)

      :ok = Work.say(run, "7", nil)
      run = wait_for(run.id, &(&1.state == "waits"))
      assert List.last(Attempts.list(run)).step == 2
    end
  end
end
