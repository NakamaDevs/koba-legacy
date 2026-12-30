defmodule Koba.StepSessionTest do
  @moduledoc "The small Claude session of one step. See `docs/specs/k23-steps-to-the-end.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture

  alias Koba.{Command, Repo, Work}
  alias Koba.Work.{Attempt, Attempts, Handoff, Outcome, Questions, Run, Schema}

  setup do
    %{root: agents!()}
  end

  defp run!(changes \\ %{}) do
    now = DateTime.utc_now(:second)

    %Run{
      id: Ecto.UUID.generate(),
      repository: "example/repo",
      number: "7",
      title: "Search all links",
      place: "headless",
      mode: "steps",
      clone: "",
      folder: ".worktrees/GH-7-search",
      branch: "feat/GH-7-search",
      started_at: now,
      changed_at: now
    }
    |> struct(changes)
    |> Repo.insert!()
  end

  defp attempt(step, state, changes \\ %{}),
    do: struct(%Attempt{step: step, attempt: 1, kind: "claude", state: state}, changes)

  defp handoff(changes), do: Map.merge(%{"result" => "done", "summary" => "Good"}, changes)

  # Starts the attempt as Koba does it, and gives its folder.
  defp start!(root, step, changes \\ %{}, how \\ "start") do
    run = run!(Map.put(changes, :clone, Path.join(root, "workspace/repo")))
    {:ok, attempt} = Attempts.start(run, [], step, "claude")
    {:ok, command} = Work.step_command(run, attempt, how, "Do the step")
    {output, status} = Command.run(command, env: Work.environment())
    folder = Path.join(root, "home/.koba/runs/#{run.id}/#{attempt.id}")
    %{run: run, attempt: attempt, folder: folder, output: output, status: status}
  end

  defp hook(folder, event, tool, input) do
    file = Path.join(folder, "input-#{System.unique_integer([:positive])}.json")
    data = %{hook_event_name: event, tool_name: tool, tool_input: input}
    File.write!(file, Jason.encode!(data))
    {answer, 0} = Command.run(["perl", Path.join(folder, "event.pl")], input: file)
    if answer != "", do: Jason.decode!(answer)["hookSpecificOutput"]
  end

  describe "the prompt of a step" do
    test "K23-AC2 has only this step and the parts that it needs", %{root: root} do
      instructions!(root, %{
        ".koba/steps/07.md" => "Program: mise run code\nUse the red file.",
        ".koba/steps/09.md" => "Use the blue file."
      })

      criteria = [%{"id" => "K1-AC1", "text" => "It finds a link"}]

      decisions = [
        %{"text" => "Use CSV", "reason" => "SECRET REASON", "options" => ["JSON"]}
      ]

      attempts = [
        attempt(1, "done", %{handoff: handoff(%{"summary" => "ONLY FOR STEP 2"})}),
        attempt(3, "done", %{
          handoff: handoff(%{"criteria" => criteria, "decisions" => decisions})
        })
      ]

      run = run!(%{prompt: "Be quick"})
      {:ok, prompt} = Work.step_prompt(run, 7, attempts)

      assert prompt =~ "Do only step 7 of 20, Tests and code, for ticket #7 of example/repo"
      assert prompt =~ "Write a test that fails"
      assert prompt =~ "Use the red file."
      assert prompt =~ "K1-AC1"
      assert prompt =~ "Use CSV"
      assert prompt =~ "- Step 5: missing"
      assert prompt =~ "The owner says:\nBe quick"
      assert prompt =~ "Do not commit."

      refute prompt =~ "Use the blue file."
      refute prompt =~ "mise run code"
      refute prompt =~ "ONLY FOR STEP 2"
      refute prompt =~ "SECRET REASON"
      refute prompt =~ "Read the ticket first"
    end

    test "K23-AC16 tells the agent to decide, and has the four reasons" do
      {:ok, prompt} = Work.step_prompt(run!(), 3, [])
      assert prompt =~ "Decide by yourself."
      for reason <- Handoff.reasons(), do: assert(prompt =~ "`#{reason}`")
      # The comments come only from the file of Koba, with the trusted accounts.
      assert prompt =~
               "Read the ticket first, only from the file of the ticket that Koba gives you."
    end

    test "K23-AC49 the result is the structured output, and the schema describes it" do
      {:ok, prompt} = Work.step_prompt(run!(), 7, [])
      assert prompt =~ "give your result with the tool StructuredOutput"
      refute prompt =~ ~s("result")
    end

    test "K23-AC10 names the missing condition until the step is done" do
      missing = [%{"name" => "criteria", "step" => 7, "text" => "No evidence for K1-AC2"}]

      attempts = [
        attempt(7, "done", %{handoff: handoff(%{})}),
        attempt(12, "returned", %{kind: "program", proof: %{"missing" => missing}})
      ]

      run = run!()
      {:ok, prompt} = Work.step_prompt(run, 7, attempts)
      assert prompt =~ "this is missing:\n- No evidence for K1-AC2"

      {:ok, prompt} = Work.step_prompt(run, 10, attempts)
      refute prompt =~ "this is missing"

      # A session that broke did not answer it.
      {:ok, prompt} = Work.step_prompt(run, 7, attempts ++ [attempt(7, "failed")])
      assert prompt =~ "No evidence for K1-AC2"

      {:ok, prompt} = Work.step_prompt(run, 7, attempts ++ [attempt(7, "done")])
      refute prompt =~ "No evidence for K1-AC2"
    end

    test "K42-AC8 each session gets the rules for the words that the owner reads" do
      failed = attempt(9, "failed", %{kind: "program", message: "A check failed"})

      for {:ok, prompt} <- [
            Work.step_prompt(run!(), 2, []),
            Work.step_prompt(run!(%{number: "9"}), 7, []),
            Work.fix_prompt(run!(%{number: "10"}), [failed])
          ] do
        assert prompt =~ "Simplified Technical English"
        assert prompt =~ "as one colleague to another"
      end
    end

    test "K42-AC4 step 7 knows what to do when no test can prove a criterion" do
      {:ok, prompt} = Work.step_prompt(run!(), 7, [])
      assert prompt =~ "give what you did and saw as `checked`"
      # Step 3 gets this rule in the schema of its result.
      schema = 3 |> Work.Schema.of() |> Jason.encode!()
      assert schema =~ "that Koba does in a later step"
    end

    test "K28-AC10 K28-AC18 the rules stay with an own text of the owner" do
      for step <- [11, 16], do: :ok = Work.Steps.save("example/repo", step, "My text.", false)
      control = "A decision does not permit a change of a control file"
      own = "Name only this ticket there, also when the changelog has lines of other tickets."
      {:ok, prompt} = Work.step_prompt(run!(), 11, [])
      assert prompt =~ "My text."
      assert prompt =~ control
      {:ok, prompt} = Work.step_prompt(run!(%{number: "8"}), 16, [])
      assert prompt =~ "My text."
      assert prompt =~ own
      refute prompt =~ control

      failed = attempt(9, "failed", %{kind: "program", message: "It broke"})
      {:ok, prompt} = Work.fix_prompt(run!(%{number: "9"}), [failed])
      assert prompt =~ control
      assert prompt =~ own
      assert Work.Steps.default(16) =~ "names only its own ticket"
      assert inspect(Schema.of(11), limit: :infinity) =~ "Only the owner can permit a file"
      assert inspect(Schema.of(9, "fix"), limit: :infinity) =~ "Only the owner can permit a file"
    end

    test "K28-AC9 step 11 gets the names of the files that the owner refused" do
      for {answer, number, text} <- [
            {"Take it out", "1", "The owner did not permit the change of these control files"},
            {"Keep only the version", "2", "says: Keep only the version"},
            {"Do it", "3", nil},
            {"Stop", "4", nil}
          ] do
        run = run!(%{number: number})
        fields = [state: "returned", proof: %{}]
        {:ok, returned} = Attempts.start(run, [], 12, "program", fields)
        parts = Map.put(question(), "control", %{"files" => ["a/mise.toml", "mise.toml"]})
        Questions.ask_koba(run, returned, "control", 12, parts)

        {:ok, prompt} = Work.step_prompt(run, 11, [returned])
        refute prompt =~ "a/mise.toml"
        Questions.answered([{hd(Questions.open(run)), answer}])

        {:ok, prompt} = Work.step_prompt(run, 11, [returned])
        if text, do: assert(prompt =~ text)
        assert prompt =~ "`a/mise.toml`, `mise.toml`" == (text != nil)

        # A session that broke did not do it, and after a good one it is done.
        broke = attempt(11, "failed", %{position: 2})
        {:ok, prompt} = Work.step_prompt(run, 11, [returned, broke])
        assert prompt =~ "`mise.toml`" == (text != nil)
        {:ok, prompt} = Work.step_prompt(run, 11, [returned, %{broke | state: "done"}])
        refute prompt =~ "`mise.toml`"
      end
    end

    test "says why a program gave the step to Claude" do
      given = attempt(8, "handed_over", %{kind: "program", message: "No step names a.txt"})
      {:ok, prompt} = Work.step_prompt(run!(), 8, [given])
      assert prompt =~ "The program of this step could not do it: No step names a.txt"
      assert prompt =~ "Commit your changes"
    end

    test "K23-AC23 a file that Koba refuses gives its name", %{root: root} do
      instructions!(root, %{".koba/steps/07.md" => String.duplicate("a", 4_001)})
      assert {:error, text} = Work.step_prompt(run!(), 7, [])
      assert text =~ ".koba/steps/07.md is too long"
    end
  end

  test "K23-AC6 a correction gets only the failure and what it needs", %{root: root} do
    instructions!(root, %{".koba/steps/09.md" => "Program: mise run verify\nCheck the page."})

    result = %{
      "status" => 2,
      "output" => "1 test failed\n```\nlink_test.exs",
      "programs" => [%{"program" => "mise run verify", "status" => 2}]
    }

    attempts = [
      attempt(2, "done", %{handoff: handoff(%{"summary" => "NOT NEEDED"})}),
      attempt(7, "done", %{handoff: handoff(%{"files" => ["lib/link.ex"]})}),
      attempt(9, "failed", %{kind: "program", message: "It ended with 2", proof: result})
    ]

    {:ok, prompt} = Work.fix_prompt(run!(), attempts)
    assert prompt =~ "Correct a failure in step 9 of 20, Local checks"
    assert prompt =~ "`mise run verify`"
    assert prompt =~ "The status of the last one: 2."
    assert prompt =~ "    1 test failed\n    ```\n    link_test.exs"
    assert prompt =~ "The files of this ticket: lib/link.ex."
    assert prompt =~ "Check the page."
    assert prompt =~ "Commit your changes"
    refute prompt =~ "NOT NEEDED"
  end

  test "a failed attempt and a correction are not the handoff of their step" do
    attempts = [
      attempt(9, "done", %{handoff: %{"summary" => "right"}}),
      attempt(9, "done", %{attempt: 2, kind: "fix", handoff: %{"summary" => "fix"}}),
      attempt(9, "failed", %{attempt: 3, handoff: %{"summary" => "failed"}}),
      attempt(7, "done", %{old: true, handoff: %{"summary" => "old"}})
    ]

    assert Attempts.handoffs(attempts) == %{9 => %{"summary" => "right"}}
  end

  test "K23-AC2 an attempt has its own folder and conversation", %{root: root} do
    started = start!(root, 7)
    assert started.status == 0, started.output

    args = read(root, "claude.args")
    assert args =~ "--session-id\n#{started.attempt.id}\n"
    assert args =~ "--settings\n#{started.folder}/settings.json\n"
    assert read(root, "claude.folder") =~ "/#{started.run.folder}\n"

    prompt = read(root, "claude.prompt")
    assert prompt =~ "Do the step"
    refute prompt =~ " FILE"

    assert File.read!(Path.join(started.folder, "step-number")) == "7\n"
    for name <- ~w(ask handoff), do: refute(File.exists?(Path.join(started.folder, name)))
    schema = started.folder |> Path.join("schema.json") |> File.read!() |> Jason.decode!()
    assert schema == Schema.of(7)
    assert args =~ "--output-format\nstream-json\n"
    assert args =~ "--permission-prompts\nnone\n"
    refute File.exists?(Path.join(Path.dirname(started.folder), "events.jsonl"))
    assert File.read!(Path.join(started.folder, "events.jsonl")) =~ "UserPromptSubmit"
    assert File.read!(Path.join(started.folder, "koba")) =~ " #{started.run.id}\n"
  end

  defp events(folder) do
    for line <-
          folder |> Path.join("events.jsonl") |> File.read!() |> String.split("\n", trim: true),
        do: Jason.decode!(line)
  end

  defp stream!(root, step, lines),
    do:
      File.write!(
        Path.join(root, "stream.#{step}"),
        Enum.map(lines, &(Jason.encode!(&1) <> "\n"))
      )

  defp says(parts, more \\ %{}),
    do: Map.merge(%{type: "assistant", message: %{content: List.wrap(parts)}}, more)

  for place <- ~w(rex headless) do
    test "K23-AC49 K23-AC54 the terminal has text, and Koba gets the result, #{place}",
         %{root: root} do
      stream!(root, 7, [
        %{type: "system", subtype: "init"},
        says(%{type: "text", text: "I read \e]0;title\athe spec ✓"}),
        says(%{
          type: "tool_use",
          name: "Bash",
          input: %{command: "echo SECRET", description: "Say"}
        }),
        %{
          type: "user",
          message: %{content: [%{type: "tool_result", is_error: false, content: "CONTENT"}]}
        },
        %{
          type: "user",
          message: %{content: [%{type: "tool_result", is_error: true, content: "Not\nfound"}]}
        },
        says(%{type: "text", text: "INSIDE"}, %{parent_tool_use_id: "a"}),
        %{
          type: "system",
          subtype: "api_retry",
          error: "server_error",
          attempt: 1,
          max_retries: 10
        }
      ])

      started = start!(root, 7, %{place: unquote(place)})
      assert started.status == 0, started.output
      assert started.output =~ "I read ]0;titlethe spec ✓"
      assert started.output =~ "→ Bash echo SECRET"
      assert started.output =~ "✗ Not found"
      assert started.output =~ "Result: done. Good."
      assert started.output =~ "claude --resume #{started.attempt.id}"
      for text <- ["CONTENT", "INSIDE", "{\"", "\e"], do: refute(started.output =~ text)

      events = events(started.folder)
      assert [%{"text" => "I read" <> _}] = Enum.filter(events, &(&1["event"] == "say"))
      assert [%{"text" => text}] = Enum.filter(events, &(&1["event"] == "retry"))
      assert text == "Claude does not answer (server_error). Try 1 of 10."

      assert %{"event" => "result", "handoff" => %{"result" => "done"}, "cost" => 0.25} =
               List.last(events)

      refute File.read!(Path.join(started.folder, "events.jsonl")) =~ ~r/SECRET|CONTENT|INSIDE/
    end
  end

  test "K23-AC50 the hook refuses a wrong output, and Koba does not get it", %{root: root} do
    File.write!(Path.join(root, "handoff.7"), ~s({"result":"changes_needed","summary":"One"}))
    %{folder: folder, status: status} = start!(root, 7)
    assert status == 1
    assert read(root, "handoff.log") =~ "result can be changes_needed only in step 10"
    result = List.last(events(folder))
    assert result["event"] == "result"
    refute Map.has_key?(result, "handoff") or Map.has_key?(result, "error")

    # A result can have no text at all.
    File.write!(Path.join(root, "handoff.7"), ~s({"result":"done","summary":"Good."}))
    stream!(root, 8, [%{type: "result", is_error: false, total_cost_usd: 0.5}])
    File.write!(Path.join(root, "break"), "")
    %{folder: folder} = start!(root, 8, %{number: "8"})
    assert %{"text" => "", "cost" => 0.5, "seconds" => 0} = List.last(events(folder))
    File.rm!(Path.join(root, "break"))
    assert start!(root, 10, %{number: "10"}).status == 0
  end

  test "K50-AC1 K50-AC2 the model goes to Claude Code, and its answer comes back", %{root: root} do
    init = %{type: "system", subtype: "init", model: "claude-haiku-4-5"}
    stream!(root, 7, [init, says([], %{message: %{model: "claude-sonnet-4-5", content: []}})])
    started = start!(root, 7)
    refute read(root, "claude.args") =~ "--model"
    text = File.read!(Path.join(started.folder, "events.jsonl"))
    {changes, _} = Outcome.read(text, started.attempt)
    # Claude Code can change the model by itself, and the last name counts.
    assert changes.model == "claude-sonnet-4-5"
    refute Enum.any?(changes.events, &(&1["event"] == "model"))

    run = run!(%{clone: Path.join(root, "workspace/repo"), place: "rex", number: "8"})
    {:ok, attempt} = Attempts.start(run, [], 8, "claude", asked_model: "haiku")
    {:ok, command} = Work.step_command(run, attempt, "start", "Do the step")
    File.write!(Path.join(root, "forget"), "")
    input = Path.join(root, "input")
    File.write!(input, "Give your result now\n")
    assert {_, 0} = Command.run(command, env: Work.environment(), input: input)
    # The second turn of the same conversation.
    args = read(root, "claude.args")
    assert args =~ "--resume\n#{attempt.id}\n"
    assert args =~ "--model\nhaiku\n"
  end

  test "#168 the session says what pays for it, and the attempt keeps it", %{root: root} do
    # The source "none" is a subscription. Each other source is an API key.
    stream!(root, 7, [%{type: "system", subtype: "init", apiKeySource: "none"}])
    started = start!(root, 7)
    text = File.read!(Path.join(started.folder, "events.jsonl"))
    {changes, _} = Outcome.read(text, started.attempt)
    assert changes.payment == "subscription"
    refute Enum.any?(changes.events, &(&1["event"] == "pays"))

    stream!(root, 8, [%{type: "system", subtype: "init", apiKeySource: "ANTHROPIC_API_KEY"}])
    started = start!(root, 8, %{number: "8"})
    text = File.read!(Path.join(started.folder, "events.jsonl"))
    assert {%{payment: "API key"}, _} = Outcome.read(text, started.attempt)

    # A session that does not say it changes nothing, so the payment stays not known.
    stream!(root, 9, [%{type: "system", subtype: "init", model: "claude-haiku-4-5"}])
    started = start!(root, 9, %{number: "9"})
    text = File.read!(Path.join(started.folder, "events.jsonl"))
    {changes, _} = Outcome.read(text, started.attempt)
    refute Map.has_key?(changes, :payment)
  end

  test "K50-AC1 K50-AC6 a later review reads only what changed, when the owner wants it" do
    review = &%{"review" => %{"commit" => &1, "files" => &2}}
    findings = [%{"text" => "SLOW", "open" => true}, %{"text" => "OLD", "open" => false}]
    given = %{"findings" => findings, "data" => %{"destroys" => true, "way_back" => "A copy"}}

    attempts = [
      attempt(9, "done", %{kind: "program", position: 1}),
      attempt(10, "changes_needed", %{
        position: 2,
        handoff: handoff(given),
        proof: review.("abc123", %{"lib/a.ex" => "1", "lib/b.ex" => "1", "lib/c.ex" => "1"})
      }),
      attempt(11, "done", %{position: 3, handoff: handoff(%{})}),
      attempt(9, "done", %{
        kind: "program",
        position: 4,
        attempt: 2,
        proof: review.("def456", %{"lib/a.ex" => "2", "lib/b.ex" => "1"})
      })
    ]

    run = run!()
    {:ok, before} = Work.step_prompt(run, 10, attempts)
    refute before =~ "This is a later review"

    :ok = Work.Models.save(%{}, true)
    {:ok, prompt} = Work.step_prompt(run, 10, attempts)
    assert [_, text] = String.split(prompt, "This is a later review")
    assert text =~ "`git diff abc123 HEAD -- FILE`:\n- `lib/a.ex`\n- `lib/c.ex`\n"
    assert text =~ "SLOW"
    assert text =~ "A copy"
    refute text =~ "lib/b.ex" or text =~ "OLD"

    # The first review, a new start by the owner, and a review without new checks are full ones.
    old = Enum.map(attempts, &%{&1 | old: &1.step >= 10})

    for list <- [[], Enum.take(attempts, 1), old, Enum.take(attempts, 3)] do
      {:ok, prompt} = Work.step_prompt(run, 10, list)
      refute prompt =~ "This is a later review"
    end

    # Only step 10 is a review.
    {:ok, prompt} = Work.step_prompt(run, 11, attempts)
    refute prompt =~ "This is a later review"
  end

  test "K23-AC51 on Rex the next message goes into the same conversation", %{root: root} do
    run = run!(%{clone: Path.join(root, "workspace/repo"), place: "rex"})
    {:ok, attempt} = Attempts.start(run, [], 7, "claude")
    {:ok, command} = Work.step_command(run, attempt, "start", "Do the step")
    File.write!(Path.join(root, "forget"), "")
    input = Path.join(root, "input")
    File.write!(input, "\nGive your result now\nAnother line\n")
    assert {output, 0} = Command.run(command, env: Work.environment(), input: input)
    assert output =~ "Koba writes the next message here."
    assert read(root, "claude.args") =~ "--resume\n#{attempt.id}\n"
    assert read(root, "claude.prompt") == "Give your result now\n"
    folder = Path.join(root, "home/.koba/runs/#{run.id}/#{attempt.id}")
    results = Enum.filter(events(folder), &(&1["event"] == "result"))
    assert Enum.map(results, &Map.has_key?(&1, "handoff")) == [false, true]

    # Koba ends the attempt after two turns without a result, so its program ends too.
    File.write!(Path.join(root, "mute"), "")
    File.write!(input, "One\nTwo\nThree\n")
    File.write!(Path.join(root, "turns"), "")
    assert {_, 1} = Command.run(command, env: Work.environment(), input: input)
    assert read(root, "turns") == "x\nx\n"
  end

  test "K23-AC40 the number of the reset wins, and a broken program has an error", %{root: root} do
    limit = %{status: "rejected", resetsAt: 1_900_000_000}

    stream!(root, 7, [
      %{type: "rate_limit_event", rate_limit_info: limit},
      says([], %{error: "rate_limit"}),
      %{type: "result", is_error: true, result: "Limit · resets 3pm"}
    ])

    File.write!(Path.join(root, "break"), "")
    %{folder: folder, status: 1} = start!(root, 7)

    assert %{"error" => "rate_limit", "resets" => 1_900_000_000, "text" => "Limit" <> _} =
             List.last(events(folder))

    File.rm!(Path.join(root, "stream.7"))
    %{folder: folder, status: 1} = start!(root, 7, %{number: "8"})
    assert %{"error" => "ended", "text" => text} = List.last(events(folder))
    assert text =~ "ended with the status 1 and without a result. It broke"
  end

  describe "K23-AC55 a session that gave its result and does not end" do
    setup %{root: root} do
      environment = Application.get_env(:koba, :work_environment)
      Application.put_env(:koba, :work_environment, [{"KOBA_END", "1"} | environment])
      handoff = %{result: "done", summary: "Kept."}
      stream!(root, 7, [%{type: "result", is_error: false, structured_output: handoff}])
      :ok
    end

    # In the second case, the program closed its output, and does not take the request to end.
    for closes? <- [false, true] do
      test "gives its result, closed output: #{closes?}", %{root: root} do
        if unquote(closes?), do: File.write!(Path.join(root, "closes"), "")

        File.write!(Path.join(root, "do.7"), """
        echo '{"hook_event_name":"Stop"}' | perl "$(cat '#{root}/run')/event.pl"
        echo $PPID > '#{root}/pid'
        while kill -0 $PPID; do sleep 0.2; done
        """)

        started = start!(root, 7)
        assert started.status == 0, started.output

        assert %{"handoff" => %{"summary" => "Kept."}, "text" => "Kept."} =
                 List.last(events(started.folder))

        pid = String.trim(read(root, "pid"))
        assert {_, 1} = System.cmd("kill", ["-0", pid], stderr_to_stdout: true)
      end
    end

    test "but not while a command works in the background", %{root: root} do
      stop = %{hook_event_name: "Stop", background_tasks: [%{id: "b"}]}
      File.write!(Path.join(root, "stop.json"), Jason.encode!(stop))

      good = %{type: "result", is_error: false, structured_output: handoff(%{})}
      File.write!(Path.join(root, "good.json"), Jason.encode!(good) <> "\n")

      # The newer result comes while the command works, and then the program ends. Its usual end
      # has a `Stop` before the result, and on a slow computer the time of 1 second ends between them.
      File.write!(Path.join(root, "do.7"), """
      perl "$(cat '#{root}/run')/event.pl" < '#{root}/stop.json'; sleep 3
      cat '#{root}/good.json'; kill -9 $PPID
      """)

      started = start!(root, 7)
      assert started.status == 0, started.output
      assert %{"handoff" => %{"summary" => "Good"}} = List.last(events(started.folder))
    end
  end

  test "K23-AC56 only Outcome has the errors after which the conversation goes on",
       %{root: root} do
    errors = Outcome.again() ++ ~w(authentication_failed invalid_request)

    for {error, number} <- Enum.with_index(errors) do
      stream!(root, 7, [
        says([], %{error: error}),
        %{type: "result", is_error: true, result: "Error"}
      ])

      File.write!(Path.join(root, "break"), "")
      started = start!(root, 7, %{place: "rex", number: "#{number}"})
      waits? = started.output =~ "Koba writes the next message here."
      assert {error, waits?} == {error, error in Outcome.again()}
    end
  end

  test "only steps 1 to 3 get the file of the ticket", %{root: root} do
    for {step, named?} <- [{3, true}, {7, false}] do
      run = run!(%{number: "#{step}", clone: Path.join(root, "workspace/repo")})
      folder = Path.join(root, "home/.koba/runs/#{run.id}")
      File.mkdir_p!(folder)
      File.write!(Path.join(folder, "ticket.md"), "# The ticket")
      {:ok, attempt} = Attempts.start(run, [], step, "claude")
      {:ok, command} = Work.step_command(run, attempt, "start", "Do the step")
      assert {_, 0} = Command.run(command, env: Work.environment())
      assert read(root, "claude.prompt") =~ "#{folder}/ticket.md" == named?
    end
  end

  test "a message continues the conversation of the attempt", %{root: root} do
    first = start!(root, 7)
    {:ok, command} = Work.step_command(first.run, first.attempt, "resume", "Give the handoff")
    assert {_, 0} = Command.run(command, env: Work.environment())
    assert read(root, "claude.args") =~ "--resume\n#{first.attempt.id}\n"
    assert read(root, "claude.prompt") =~ ~r/\AGive the handoff\s*\z/
  end

  describe "K23-AC15 Claude cannot act" do
    setup %{root: root} do
      instructions!(root, %{
        ".koba/steps/12.md" => "Program: koba:push-main",
        ".koba/steps/17.md" => "Program: ./scripts/ship.sh --all",
        "apps/web/.koba/steps/17.md" => "Program: mise run deploy:web"
      })

      :ok
    end

    test "the settings refuse in both places", %{root: root} do
      for place <- ~w(headless rex) do
        # An old permission to push does not count here.
        started = start!(root, 7, %{place: place, may_push: true, number: place})
        assert started.status == 0, started.output
        settings = started.folder |> Path.join("settings.json") |> File.read!() |> Jason.decode!()
        permissions = settings["permissions"]
        assert Map.keys(permissions) == ~w(allow deny)
        # Only the program `tab` of this run is permitted (#34).
        assert [_, _] = permissions["allow"]

        for rule <- permissions["allow"],
            do: assert(rule =~ ~r{\ABash\((~|/.*)/\.koba/runs/[-0-9a-f]+/tab:\*\)\z})

        for rule <- [
              "Bash(git push:*)",
              "Bash(gh pr merge:*)",
              "Bash(gh pr create:*)",
              "Bash(gh release create:*)",
              "Bash(rex:*)",
              "Bash(./scripts/ship.sh --all:*)",
              "Bash(mise run deploy:web:*)",
              "AskUserQuestion"
            ],
            do: assert(rule in permissions["deny"], rule)

        refute inspect(permissions) =~ "koba:push-main"
      end
    end

    test "the hook refuses each way to write the command", %{root: root} do
      %{folder: folder} = start!(root, 7)

      refused = [
        "git push",
        "cd app && git -C \"a b\" -c x=y push origin main",
        "sh -c 'git push'",
        "gh pr -R example/repo merge 1",
        "gh release create v1",
        "gh workflow run deploy.yml",
        "gh api -X PUT repos/example/repo/pulls/1/merge",
        "rex new x",
        "true; /opt/bin/rex ls",
        "scripts/ship.sh --all",
        "sh ./scripts/ship.sh   --all --now",
        "cd apps/web && mise run deploy:web"
      ]

      permitted = [
        "git status && git log --oneline",
        "git stash list",
        "gh release view v1",
        "gh pr view 1",
        "gh api repos/example/repo/pulls/1",
        "cat lib/koba/work/rex.ex",
        "git add scripts/ship.sh",
        "mise run deploy:web-docs",
        "mix test"
      ]

      # Each call starts a program, so some of them run at the same time.
      answers =
        (refused ++ permitted)
        |> Task.async_stream(
          &{&1, hook(folder, "PreToolUse", "Bash", %{command: &1})["permissionDecision"]},
          max_concurrency: 4,
          timeout: :infinity
        )
        |> Enum.map(fn {:ok, answer} -> answer end)

      assert for({command, "deny"} <- answers, do: command) == refused

      for tool <- ~w(mcp__github__merge_pull_request mcp__github__push_files AskUserQuestion),
          do: assert(hook(folder, "PreToolUse", tool, %{})["permissionDecision"] == "deny")

      refute hook(folder, "PreToolUse", "mcp__github__pull_request_read", %{})

      # A refused question does not say that the agent waits for the owner.
      events = File.read!(Path.join(folder, "events.jsonl"))
      lines = events |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
      asked = Enum.filter(lines, &(&1["tool"] == "AskUserQuestion"))
      assert Enum.map(asked, & &1["event"]) == ["refused"]
      refute events =~ "ship.sh"
    end

    test "no question of Claude Code waits in the terminal", %{root: root} do
      %{folder: folder} = start!(root, 7, %{place: "rex"})

      for {tool, input} <- [
            {"Bash", %{command: "git push"}},
            {"AskUserQuestion", %{}},
            {"ExitPlanMode", %{}}
          ] do
        answer = hook(folder, "PermissionRequest", tool, input)
        assert answer["decision"]["behavior"] == "deny"
      end
    end
  end

  # The settings of the owner in Claude can give Koba to each session, so also to an agent of Koba.
  defp only_reads_koba(folder) do
    for tool <- ~w(mcp__koba__start mcp__Koba-local__start mcp__plugin_tools_koba__start) do
      answer =
        hook(folder, "PreToolUse", tool, %{input: %{repository: "example/repo", number: 8}})

      assert answer["permissionDecision"] == "deny", tool
      assert answer["permissionDecisionReason"] =~ "An agent of Koba does not start a ticket."
    end

    for {tool, input} <- [
          {"mcp__koba__act", %{input: %{name: "queue_add"}}},
          {"Bash", %{command: "koba act queue_start"}},
          {"Bash", %{command: "cd /tmp && KOBA_PORT=1 ./bin/koba act"}}
        ] do
      answer = hook(folder, "PreToolUse", tool, input)
      assert answer["permissionDecision"] == "deny", inspect(input)
      assert answer["permissionDecisionReason"] =~ "changes nothing in Koba"
    end

    for command <- ["koba page agents", "git commit -m 'docs: say what koba act does'"],
        do: refute(hook(folder, "PreToolUse", "Bash", %{command: command}), command)

    for tool <- ~w(mcp__koba__status mcp__koba__tickets mcp__koba__ticket mcp__koba__questions
                   mcp__other__start),
        do: refute(hook(folder, "PreToolUse", tool, %{}), tool)
  end

  test "K33-AC15 an agent of a step cannot start a ticket through MCP", %{root: root} do
    for {place, number} <- [{"headless", "7"}, {"rex", "8"}] do
      %{folder: folder} = start!(root, 7, %{place: place, number: number})
      only_reads_koba(folder)
    end
  end

  test "K23-AC26 an old run keeps its conversation and its rules", %{root: root} do
    ticket = %{
      repository: "example/repo",
      number: 7,
      title: "Search",
      url: "https://example.test/7",
      work: [],
      parts: [],
      step: nil
    }

    {:ok, run} = Work.start(ticket, %{"place" => "headless", "may_push" => "true"})
    run = wait_for(run.id, &(&1.state == "waits"))
    folder = Path.join(root, "home/.koba/runs/#{run.id}")
    settings = folder |> Path.join("settings.json") |> File.read!() |> Jason.decode!()

    assert settings["permissions"]["allow"] == ["Bash(#{folder}/step:*)", "Bash(#{folder}/ask:*)"]
    refute "Bash(git push:*)" in settings["permissions"]["deny"]
    refute "AskUserQuestion" in settings["permissions"]["deny"]
    refute hook(folder, "PreToolUse", "Bash", %{command: "git push"})
    assert read(root, "claude.args") =~ "--session-id\n#{run.id}\n"
    # K33-AC15 is also for a run without steps.
    only_reads_koba(folder)
  end
end
