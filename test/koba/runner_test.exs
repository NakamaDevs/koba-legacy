defmodule Koba.RunnerTest do
  @moduledoc "A run goes from step to step. See `docs/specs/k23-steps-to-the-end.md`."
  use Koba.RunnerCase, async: false

  import Koba.AgentFixture
  import Koba.ApiFixture, only: [ask: 2, ask: 3, issue: 1, observe!: 1]
  import Koba.GitFixture, only: [git!: 2]

  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempt, Attempts, Decision, Questions, Rex, Runner, Server, Steps}

  @moduletag timeout: 120_000

  setup do
    root = agents!()
    source = Path.join(root, "source")
    clone = Path.join(root, "workspace/repo")

    for folder <- [source, clone],
        {key, value} <- [
          {"user.name", "Synthetic"},
          {"user.email", "synthetic@example.test"},
          {"commit.gpgsign", "false"},
          {"receive.denyCurrentBranch", "ignore"}
        ],
        do: git!(folder, ["config", key, value])

    program(root, "mise", """
    echo "$*" >> "#{root}/mise.log"
    [ ! -e "#{root}/mise.fails" ]
    """)

    # GitHub has no tests for a commit, and no release until this program makes one.
    program(root, "gh", """
    echo "$*" >> "#{root}/gh.log"
    case "$*" in
      "release view"*) [ -e "#{root}/released" ] ;;
      "release create"*) echo "$*" > "#{root}/released" ;;
    esac
    """)

    Application.put_env(:koba, :read_ticket, fn _, _, _ ->
      {:ok, %{title: "Search all links", body: "Add a search.", comments: []}}
    end)

    on_exit(fn -> Application.delete_env(:koba, :read_ticket) end)

    Repo.insert!(%Koba.Tasks.Catalog{
      repository: "example/repo",
      tasks: [%{"name" => "checks", "code" => "", "depends" => []}]
    })

    %{root: root, source: source, clone: clone}
  end

  defp program(root, name, text) do
    path = Path.join(root, "bin/#{name}")
    File.write!(path, "#!/bin/sh\n" <> text)
    File.chmod!(path, 0o755)
  end

  defp ticket(changes \\ %{}) do
    Map.merge(
      %{
        repository: "example/repo",
        number: 7,
        title: "Search",
        url: "https://example.test/7",
        work: [],
        parts: [],
        step: nil
      },
      changes
    )
  end

  defp start!(place, options \\ %{}) do
    {:ok, run} =
      Work.start(ticket(), Map.merge(%{"place" => place, "mode" => "steps"}, options))

    run
  end

  defp handoff!(root, step, changes) do
    handoff = Map.merge(%{result: "done", summary: "Step #{step} is good."}, changes)
    File.write!(Path.join(root, "handoff.#{step}"), Jason.encode!(handoff))
  end

  defp does!(root, step, text), do: File.write!(Path.join(root, "do.#{step}"), text)

  # A ticket that gives all its evidence.
  defp complete!(root) do
    handoff!(root, 3, %{
      criteria: [%{id: "K1-AC1", text: "It finds a link"}],
      files: ["docs/spec.md"]
    })

    does!(root, 3, "mkdir -p docs; echo spec > docs/spec.md")
    handoff!(root, 5, %{files: ["lib/link.ex", "test/link_test.exs", "CHANGELOG.md"]})
    does!(root, 7, "mkdir -p lib test; echo code > lib/link.ex; echo K1-AC1 > test/link_test.exs")

    handoff!(root, 7, %{
      summary: "Search finds all links.",
      files: ["lib/link.ex", "test/link_test.exs"],
      evidence: [%{criterion: "K1-AC1", test: "test/link_test.exs"}],
      decisions: [%{text: "Use one index", reason: "It is fast"}]
    })

    instructions!(root, %{".koba/steps/12.md" => "Program: koba:push-main"})
  end

  # The same ticket with a run that did steps 1 to 5. Only the first two tests need them all.
  defp middle!(root, place) do
    complete!(root)

    # The server has no tests, and nobody looks at the real system.
    for step <- [13, 14, 19, 20], do: :ok = Steps.save("example/repo", step, "Nothing", true)
    now = DateTime.utc_now(:second)

    run =
      Repo.insert!(%Work.Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "7",
        title: "Search",
        place: place,
        mode: "steps",
        engine: Koba.Flow.Engine.new(),
        clone: Path.join(root, "workspace/repo"),
        folder: ".worktrees/GH-7-search",
        branch: "feat/GH-7-search",
        started_at: now,
        changed_at: now
      })

    worktree!(run)

    for step <- [1, 2, 3, 5], reduce: [] do
      attempts ->
        file = Path.join(root, "handoff.#{step}")
        text = if File.exists?(file), do: File.read!(file), else: ~s({"summary": "Good."})
        handoff = Map.merge(%{"result" => "done", "decisions" => []}, Jason.decode!(text))
        fields = [state: "done", handoff: handoff, finished_at: now]
        {:ok, attempt} = Attempts.start(run, attempts, step, "claude", fields)
        attempts ++ [attempt]
    end

    run
  end

  defp launch!(run) do
    :ok = Server.launch(run)
    run
  end

  defp steps(run), do: for(a <- Attempts.list(run), do: {a.step, a.kind, a.state})
  # The last step is done, or something stopped the run.
  defp ended(run),
    do: wait_for(run.id, &(&1.finished_at != nil or (&1.state == "waits" and &1.step == 20)))

  defp waits(run), do: wait_for(run.id, &(&1.state == "waits"))
  defp main(source), do: git!(source, ~w(rev-parse main))

  # `runner_durable_test.exs` compiles this file again as `Koba.RunnerDurableTest`.
  test "K85-AC1 the module gives the mode: the engine of a run, and the writes", %{root: root} do
    durable = __MODULE__ == Koba.RunnerDurableTest or System.get_env("KOBA_TEST_DURABLE") == "1"

    assert middle!(root, "headless").engine == if(durable, do: "flow", else: "runner")
    # A connection outside the pool sees only committed writes.
    options = Keyword.take(Repo.config(), ~w(hostname port username password database)a)
    connection = start_supervised!({Postgrex, options})

    rows = Postgrex.query!(connection, "select repository from repository_tasks", []).rows
    assert rows == if(durable, do: [["example/repo"]], else: [])
  end

  test "K23-AC9 K23-AC8 K23-AC24 from step 1 to 20 without a question", context do
    %{root: root, source: source} = context
    complete!(root)

    instructions!(root, %{
      ".koba/steps/16.md" => "Program: koba:release\nMove the lines to the new version.",
      ".koba/steps/17.md" => "Program: echo deployed >> '#{root}/deploy.log'"
    })

    does!(root, 16, """
    printf '# Changelog\\n\\n## [Unreleased]\\n\\n## [1.1.0] - 2026-12-26\\n\\n- Search\\n' > CHANGELOG.md
    git add -A; git commit -q -m 'chore: release 1.1.0'
    """)

    handoff!(root, 16, %{files: ["CHANGELOG.md"]})
    run = start!("headless", %{"text" => "Be quick"}) |> ended()

    assert steps(run) == [
             {1, "program", "done"},
             {2, "claude", "done"},
             {3, "claude", "done"},
             {5, "claude", "done"},
             {6, "program", "done"},
             {7, "claude", "done"},
             {8, "program", "done"},
             {9, "program", "done"},
             {10, "claude", "done"},
             {12, "program", "done"},
             {13, "program", "done"},
             {14, "program", "done"},
             {16, "program", "handed_over"},
             {16, "claude", "done"},
             # The commit of the version needs its own checks, but no new review.
             {16, "program", "returned"},
             {9, "program", "done"},
             {12, "program", "done"},
             {13, "program", "done"},
             {14, "program", "done"},
             {16, "program", "done"},
             {17, "program", "done"},
             {19, "claude", "done"},
             {20, "program", "done"}
           ]

    assert {run.state, run.step} == {"waits", 20}
    assert Work.phase(run, []) == :done
    # The run stays the agent of the ticket, so the ticket shows "done".
    assert Work.of(Work.active(), run).id == run.id
    assert run.message =~ "# Report for #7"
    assert run.cost == 0.25 * 7
    assert Questions.all(run) == []
    assert git!(source, ~w(log -1 --format=%s main)) == "chore: release 1.1.0"
    assert git!(source, ~w(rev-parse v1.1.0)) == main(source)
    assert read(root, "released") =~ "release create v1.1.0"
    assert read(root, "deploy.log") == "deployed\n"

    valid = run |> Attempts.list() |> Attempts.valid()

    for {step, action} <- [
          {12, "koba:push-main"},
          {16, "koba:release"},
          {17, "echo deployed >> '#{root}/deploy.log'"}
        ] do
      assert %{"action" => ^action, "commit" => commit, "result" => "done"} = valid[step].proof
      assert commit == main(source)
      assert Enum.all?(valid[step].proof["conditions"], & &1["ok"])
    end

    assert valid[16].handoff["version"] == "1.1.0"

    assert [%Decision{text: "Use one index", workspace_id: "ws-" <> _ = workspace}] =
             Repo.all(Decision)

    # The decision keeps the workspace of its run (#122).
    assert workspace == Koba.Work.get(run.id).workspace_id
    assert read(root, "prompt.2") =~ "ticket.md"
    assert read(root, "prompt.7") =~ "K1-AC1"
    refute File.exists?(Path.join(root, "rex.log"))
  end

  test "K23-AC1 K23-AC2 one session with one tab for each step", %{root: root} do
    complete!(root)
    run = start!("rex") |> ended()
    assert run.step == 20

    lines = root |> read("rex.log") |> String.split("\n")
    new = Enum.filter(lines, &(&1 =~ ~r/^new /))
    tabs = Enum.filter(lines, &(&1 =~ ~r/^window new /))
    assert [first] = new
    # The name of the session starts with its project (#70).
    assert first =~ ~r/new repo-GH-7-search --window 01 Backlog \[[-0-9a-f]+\] --keep-open/

    names =
      for tab <- tabs,
          [_, name] <- [Regex.run(~r/-s session:1 (.*?) --focus=false/, tab)],
          do: String.replace(name, ~r/ \[[-0-9a-f]+\]$/, "")

    assert names == [
             "02 Triage",
             "03 Requirements and spec",
             "05 Plan",
             "06 Started",
             "07 Tests and code",
             "08 Committed on a branch",
             "09 Local checks",
             "10 Review",
             "12 Push to main",
             "13 On main",
             "14 Automated tests",
             "19 Acceptance on the real system",
             "20 Published and reported"
           ]

    # Each step has its own tab: one session, 13 more tabs, and no second program in a tab.
    assert length(tabs) == 13
    refute Enum.any?(lines, &(&1 =~ ~r/^run /))

    # No tab of an earlier step closes while the run works. All steps ended well, so Koba closes the 14 tabs
    # after the last step (#72).
    run = wait_for(run.id, &(&1.tabs_closed_at != nil))
    assert Enum.all?(Attempts.list(run), &(&1.block == nil))
    log = read(root, "rex.log")
    assert length(Regex.scan(~r/^block close /m, log)) == 14
    [before_last, _] = String.split(log, ~r/^window new -s session:1 20 /m, parts: 2)
    refute before_last =~ "block close"
  end

  test "K38-AC10 a new step and a second try do not move the view", %{root: root} do
    app!(root)
    run = middle!(root, "rex")
    Work.update(run, session: "session:1")
    File.write!(Path.join(root, "silent"), "")
    launch!(run)
    wait_for(run.id, &(&1.step == 7 and &1.block != nil))
    File.write!(Path.join(root, "ended"), "")
    look_for(run.id, &(&1.state == "waits"))

    lines = root |> read("rex.log") |> String.split("\n", trim: true)
    tabs = Enum.filter(lines, &(&1 =~ ~r/^window new /))
    [first, retry] = Enum.filter(Attempts.list(run), &(&1.step == 7))
    assert Enum.any?(tabs, &(&1 =~ "07 Tests and code [#{first.id}] --focus=false"))

    # The second try starts in the tab of the step, below the old program, and the tab gets its name (#72).
    again = Enum.filter(lines, &(&1 =~ ~r/^run /))
    assert [second] = again
    assert second =~ ~r/^run -s session:1 -b block:t\d+ --split=below /

    assert Enum.any?(
             lines,
             &(&1 =~ ~r/^window rename -s session:1 \S+ 07 Tests and code \(2\) \[#{retry.id}\]$/)
           )

    assert Enum.all?(tabs ++ again, &(&1 =~ " --focus=false "))
    refute Enum.any?(lines, &(&1 =~ ~r/^(new|open) |block focus|session\.select/))
  end

  test "K23-AC2 two looks at the same end start one step", %{root: root} do
    run = middle!(root, "rex")
    File.write!(Path.join(root, "silent"), "")
    tasks = Enum.map(1..4, fn _ -> Task.async(fn -> Runner.go(run) end) end)
    # The normal limit of 5 seconds is too short on a busy computer.
    Task.await_many(tasks, 60_000)
    # The program of step 6 ends at once, and the session of step 7 says nothing.
    wait_for(run.id, &(&1.step == 7 and &1.block != nil))
    for _ <- 1..4, do: Server.news(run.id)
    assert Enum.drop(steps(run), 4) == [{6, "program", "done"}, {7, "claude", "starting"}]
    assert length(Regex.scan(~r/^(new|window new) /m, read(root, "rex.log"))) == 2
  end

  test "a session that closes gives a new one for the next tab", %{root: root} do
    run = middle!(root, "rex")
    File.write!(Path.join(root, "silent"), "")
    Work.update(run, session: "session:1")
    File.write!(Path.join(root, "nosession"), "")
    launch!(run)
    wait_for(run.id, &(&1.step == 7 and &1.block != nil))
    log = read(root, "rex.log")
    assert log =~ ~r/window new -s session:1 06 Started \[[-0-9a-f]+\] --focus=false/
    assert log =~ "new repo-GH-7-search --window 06 Started ["
  end

  test "Koba asks one time for a handoff that is missing", %{root: root} do
    run = middle!(root, "headless")
    File.write!(Path.join(root, "mute"), "")
    launch!(run)
    waits(run)
    # Two sessions, and each one got a second request.
    assert Enum.drop(steps(run), 5) == [{7, "claude", "failed"}, {7, "claude", "failed"}]
    assert read(root, "claude.steps") == "7\n7\n7\n7\n"
    assert read(root, "prompt.7") =~ "Koba has no handoff of this step"

    assert [%{parts: %{"question" => "May Koba go on with step 7?"}} = question] =
             Questions.open(run)

    File.rm!(Path.join(root, "mute"))
    File.write!(Path.join(root, "forget"), "")
    assert :ok = Work.answer(question.id, "Go on")
    assert ended(run).state == "waits"
    assert Enum.count(steps(run), &(elem(&1, 0) == 7)) == 3
  end

  test "K23-AC6 K23-AC7 a program that fails gets three corrections, and then Koba asks",
       context do
    %{root: root} = context
    run = middle!(root, "headless")
    File.write!(Path.join(root, "mise.fails"), "")
    launch!(run)
    run = waits(run)

    fixes = Enum.filter(steps(run), &(elem(&1, 0) == 9))
    assert Enum.count(fixes, &(elem(&1, 1) == "fix")) == 3
    assert Enum.count(fixes, &(elem(&1, 1) == "program")) == 4
    assert read(root, "prompt.9") =~ "These checks failed: checks"
    attempts = Attempts.list(run)
    labels = for a <- attempts, a.step == 9, do: Attempts.label(attempts, a)

    assert Enum.take(labels, 3) == [
             "09 Local checks",
             "09 Local checks, fix 1",
             "09 Local checks (2)"
           ]

    assert [question] = Questions.open(run)
    assert question.parts["question"] == "May Koba go on with step 9?"
    assert Work.phase(run, [question]) == :decision

    # The yes starts the step again, and the limits count from there.
    File.rm!(Path.join(root, "mise.fails"))
    assert :ok = Work.answer(question.id, "Go on")
    assert {12, "program", "done"} = run |> ended() |> steps() |> List.last()
  end

  # A false smolvm: it keeps the state of each machine, and sends each command to the test.
  defp machines!(owner) do
    {:ok, small} = Agent.start_link(fn -> %{} end)

    runner = fn words, _options ->
      send(owner, {:smolvm, words})

      case words do
        ["smolvm", "machine", "create", "--name", name | _] ->
          {"", Agent.update(small, &Map.put(&1, name, "created")) && 0}

        ["smolvm", "machine", word, "--name", name | _] when word in ~w(start resume) ->
          {"", Agent.update(small, &Map.put(&1, name, "running")) && 0}

        ["smolvm", "machine", word, "--name", name | _] when word in ~w(pause stop) ->
          {"",
           Agent.update(small, &Map.put(&1, name, if(word == "pause", do: "paused", else: word))) &&
             0}

        ["smolvm", "machine", "delete", "--name", name | _] ->
          {"", Agent.update(small, &Map.delete(&1, name)) && 0}

        ["smolvm", "machine", "ls", "--json"] ->
          {Jason.encode!(
             for {name, state} <- Agent.get(small, & &1), do: %{name: name, state: state}
           ), 0}

        ["smolvm", "pack", "create", "--from-vm", _name, "-o", output] ->
          {"", File.write!(output <> ".smolmachine", "image") && 0}

        ["smolvm", "machine", "data-dir" | _] ->
          {"/machines\n", 0}

        ["du" | _] ->
          {"3000\t/machines\n", 0}

        ["smolvm", "machine", "exec" | _] ->
          {"", 0}
      end
    end

    Application.put_env(:koba, :smolvm_installed, true)
    Application.put_env(:koba, :smolvm_runner, runner)
    Application.put_env(:koba, :smolvm_wait, 1)
    Application.put_env(:koba, :machine_mise, "v2026.1.2")
    Application.put_env(:koba, :machine_free, %{})

    on_exit(fn ->
      Application.put_env(:koba, :smolvm_installed, false)

      for name <- ~w(smolvm_runner smolvm_wait machine_mise)a,
          do: Application.delete_env(:koba, name)
    end)
  end

  test "K118-AC21 K118-AC28 step 9 of a run has its checks from the machine of the ticket",
       context do
    %{root: root, source: source, clone: clone} = context
    # An image needs the tools of the repository.
    File.write!(Path.join(source, "mise.toml"), "[tools]\n")
    git!(source, ~w(add -A))
    git!(source, ~w(commit -q -m tools))
    git!(clone, ~w(pull -q))
    run = middle!(root, "headless")
    Work.save_setting(checks_place: "machine")
    machines!(self())
    # An earlier step puts the branch on the newest commit of the server.
    server = git!(clone, ~w(rev-parse origin/main))
    launch!(run)

    assert {12, "program", "done"} = run |> ended() |> steps() |> List.last()
    assert {9, "program", "done"} in steps(run)

    # The machine comes from the image of the repository, with a list of hosts and no open network.
    assert_received {:smolvm,
                     ["smolvm", "machine", "create", "--name", name, "--from", image | limits]}

    assert name =~ ~r/\Akoba-repo-7-\d+\z/
    assert image =~ ".koba/images/example-repo-"
    assert Enum.take(limits, -2) == ["--allow-host", List.last(Koba.Sandbox.Hosts.default())]
    refute "--net" in limits

    # The guest gets the place where the branch left the default branch of the server.
    assert_received {:smolvm,
                     ["smolvm", "machine", "exec", "--name", ^name, "-i", "--", "sh", "-c", _] ++
                       ["koba", "sh", "-c", _, "koba", _revision, "origin/main", base]}

    assert base == server

    # The check ran there, and the program of the step did not run it a second time on this computer.
    assert_received {:smolvm,
                     ["smolvm", "machine", "exec", "--name", ^name, "--", "sh", "-c", _, "koba"] ++
                       [
                         "env",
                         "MISE_YES=1",
                         "NO_COLOR=1",
                         "sh",
                         "-lc",
                         _,
                         "koba",
                         ".",
                         "mise run checks"
                       ]}

    assert_received {:smolvm, ["smolvm", "machine", "pause", "--name", ^name]}
    refute File.exists?(Path.join(root, "mise.log")) and read(root, "mise.log") =~ "run checks"
  end

  test "K23-AC45 a rule of the repository stops the push, and no session starts for it",
       context do
    run = middle!(context.root, "headless")
    instructions!(context.root, %{".nakama/delivery.json" => ~s({"mode":"collaborative"})})
    before = main(context.source)
    run = run |> launch!() |> waits()

    assert {12, "program", "failed"} = List.last(steps(run))
    refute Enum.any?(steps(run), &match?({12, "fix", _}, &1))
    assert main(context.source) == before
    assert [question] = Questions.open(run)
    assert question.parts["question"] =~ "A rule does not permit step 12"
    assert question.parts["why_now"] =~ "asks for a pull request with an approval"

    # Without a change of the rule, the same question comes again.
    assert :ok = Work.answer(question.id, "Go on")
    run = wait_for(run.id, &(&1.state == "waits" and Questions.open(&1) != []))
    assert Enum.count(steps(run), &match?({12, _, _}, &1)) == 2
  end

  test "K23-AC10 K28-AC11 a missing criterion goes back to step 7, and then Koba asks", context do
    %{root: root, source: source} = context
    run = middle!(root, "headless")
    before = main(source)

    does!(
      root,
      7,
      "mkdir -p lib test; echo code > lib/link.ex; echo nothing > test/link_test.exs"
    )

    launch!(run)
    run = waits(run)

    assert read(root, "prompt.7") =~ "this is missing:\n- No evidence for K1-AC1"
    # Step 7 changed nothing, so a third round would give the same.
    assert Enum.count(steps(run), &(&1 == {12, "program", "returned"})) == 2
    assert main(source) == before
    assert [question] = Questions.open(run)
    assert Enum.map(question.parts["answers"], & &1["name"]) == ["Do it", "Try again", "Stop"]
    # K42-AC8: words, and not an identifier.
    assert question.parts["why_now"] == "No test or task proves this yet: It finds a link"

    # K23-AC18: the yes is for this commit.
    assert :ok = Work.answer(question.id, "Do it")
    run = ended(run)
    proof = (run |> Attempts.list() |> Attempts.valid())[12].proof
    assert proof["owner"] and proof["commit"] == main(source)
    refute proof["commit"] == before
  end

  # Step 7 checked the criterion by hand, because no test can prove it.
  defp by_hand!(root) do
    handoff!(root, 7, %{
      files: ["lib/link.ex", "test/link_test.exs"],
      evidence: [%{criterion: "K1-AC1", checked: "I opened the page and saw the link."}]
    })

    does!(root, 7, "mkdir -p lib test; echo code > lib/link.ex; echo no > test/link_test.exs")
  end

  test "K42-AC1 K42-AC2 K42-AC5 one question about a result that no test can prove", context do
    %{root: root, source: source} = context
    run = middle!(root, "headless")
    before = main(source)
    by_hand!(root)
    run = run |> launch!() |> waits()

    assert Enum.count(steps(run), &(elem(&1, 0) == 7)) == 1
    assert main(source) == before
    assert [%{reason: "koba:results", parts: parts} = question] = Questions.open(run)

    assert [%{"text" => "It finds a link", "checked" => "I opened the page and saw the link."}] =
             parts["results"]

    # The owner reads words, and not the identifier of a criterion.
    refute Jason.encode!(Map.delete(parts, "results")) =~ "K1-AC1"
    assert Enum.map(parts["answers"], & &1["name"]) == ["Accept", "Check again", "Stop"]

    assert :ok = Work.answer(question.id, "Accept")
    run = ended(run)
    assert {12, "program", "done"} = List.last(steps(run))
    refute main(source) == before
    assert length(Questions.all(run)) == 1
    assert Enum.count(steps(run), &(elem(&1, 0) == 7)) == 1
  end

  test "K42-AC6 the owner asks for another check, and step 7 gets the words", context do
    run = middle!(context.root, "headless")
    by_hand!(context.root)
    run = run |> launch!() |> waits()
    [question] = Questions.open(run)
    assert :ok = Work.answer(question.id, "Look at the second page too")
    run = wait_for(run.id, &(&1.state == "waits" and Questions.open(&1) != []))
    assert Enum.count(steps(run), &(elem(&1, 0) == 7)) == 2
    assert read(context.root, "prompt.7") =~ "Look at the second page too"
    assert read(context.root, "prompt.7") =~ "The owner did not accept"
  end

  test "K42-AC5 the API cannot accept a result, and the page can", context do
    run = middle!(context.root, "headless")
    by_hand!(context.root)
    run = run |> launch!() |> waits()
    question = refuses_each_answer!(context, run, ["Accept", "Check again", "Stop"])
    assert question.reason == "koba:results"
  end

  test "K42-AC7 Koba does not recommend the same try again", %{root: root} do
    run = middle!(root, "headless")
    text = String.duplicate("The server does not answer. ", 13) <> "This is the end."
    handoff!(root, 7, %{result: "failed", summary: text, files: [], evidence: []})
    launch!(run)
    run = waits(run)
    assert [%{parts: parts} = question] = Questions.open(run)
    assert parts["recommended"]["answer"] == "Go on"
    # The owner reads the full text.
    assert parts["why_now"] =~ "This is the end."

    assert :ok = Work.answer(question.id, "Go on")
    run = wait_for(run.id, &(&1.state == "waits" and Questions.open(&1) != []))
    assert [%{parts: parts}] = Questions.open(run)
    assert parts["recommended"]["answer"] == "Stop"
    assert parts["why_now"] =~ "You already said \"Go on\""
  end

  # Step 7 also changes a file that controls the checks, and gives a decision for it.
  defp control!(root, test) do
    does!(root, 7, """
    mkdir -p lib test; echo code > lib/link.ex; echo #{test} > test/link_test.exs
    echo '[tasks]' > mise.toml
    """)

    handoff!(root, 7, %{
      files: ["lib/link.ex", "test/link_test.exs", "mise.toml"],
      evidence: [%{criterion: "K1-AC1", test: "test/link_test.exs"}],
      decisions: [%{text: "Add a task", reason: "The owner permits it", evidence: ["mise.toml"]}]
    })
  end

  test "K28-AC1 K28-AC8 K28-AC9 a control file outside the plan asks at once", context do
    %{root: root, source: source} = context
    run = middle!(root, "headless")
    before = main(source)
    control!(root, "K1-AC1")
    run = run |> launch!() |> waits()

    assert List.last(steps(run)) == {12, "program", "returned"}
    assert Enum.count(steps(run), &(elem(&1, 0) == 9)) == 1
    refute List.keymember?(steps(run), 11, 0)
    assert main(source) == before
    assert [%{reason: "koba:control", parts: parts}] = Questions.open(run)
    assert Enum.map(parts["answers"], & &1["name"]) == ["Do it", "Take it out", "Stop"]

    assert %{"files" => ["mise.toml"], "cut" => false, "hidden" => false, "diff" => diff} =
             parts["control"]

    assert diff =~ "+[tasks]"
    assert [%{"step" => 7, "text" => "Add a task"}] = parts["control"]["reasons"]
    refute run.message =~ "[tasks]"

    # The button for all recommendations does not permit the file. A review read the change, and a decision
    # gives its reason, so Koba recommends nothing, and the question stays open.
    does!(root, 11, "rm mise.toml")
    handoff!(root, 11, %{files: ["mise.toml"]})
    refute parts["recommended"]
    assert :ok = Work.accept(run)
    assert [%{reason: "koba:control", state: "open"} = question] = Questions.open(run)
    assert steps(Work.get(run.id)) == steps(run)
    assert :ok = Work.answer(question.id, "Take it out")
    run = ended(run)
    assert read(root, "prompt.11") =~ "control files: `mise.toml`. Take it out"
    assert Enum.count(steps(run), &(elem(&1, 0) == 11)) == 1
    assert {12, "program", "done"} = List.last(steps(run))
    refute git!(source, ~w(ls-tree --name-only main)) =~ "mise.toml"
    assert [%{answer: "Take it out"}] = Questions.all(run)
  end

  test "K28-AC3 K28-AC5 one yes for a control file, also on a new base", context do
    %{root: root, source: source} = context
    run = middle!(root, "headless")
    control!(root, "nothing")
    run = run |> launch!() |> waits()
    assert [%{reason: "koba:control"} = question] = Questions.open(run)
    refute List.keymember?(Enum.drop(steps(run), 6), 7, 0)

    # Another person changes the main branch, and step 7 makes the evidence that is missing too.
    instructions!(root, %{"other.txt" => "other"})
    control!(root, "K1-AC1")
    assert :ok = Work.answer(question.id, "Do it")
    run = ended(run)

    assert Enum.drop(steps(run), 4) == [
             {6, "program", "done"},
             {7, "claude", "done"},
             {8, "program", "done"},
             {9, "program", "done"},
             {10, "claude", "done"},
             {12, "program", "returned"},
             {12, "program", "returned"},
             {7, "claude", "done"},
             {8, "program", "done"},
             {9, "program", "done"},
             {10, "claude", "done"},
             {12, "program", "base"},
             {6, "program", "done"},
             {9, "program", "done"},
             {12, "program", "done"}
           ]

    assert length(Questions.all(run)) == 1
    files = git!(source, ~w(ls-tree --name-only main))
    assert files =~ "mise.toml" and files =~ "other.txt"
  end

  test "a stop at the question about a control file asks again", context do
    run = middle!(context.root, "headless")
    control!(context.root, "K1-AC1")
    run = run |> launch!() |> waits()
    [question] = Questions.open(run)
    assert :ok = Work.answer(question.id, "Stop")
    assert Work.get(run.id).state == "stopped"
    assert :ok = Work.say(Work.get(run.id), nil, "Go on")
    run = wait_for(run.id, &(&1.state == "waits" and Questions.open(&1) != []))
    assert [%{reason: "koba:control"}] = Questions.open(run)
    refute List.keymember?(steps(run), 11, 0)
  end

  ## The API. See `docs/specs/k31-act-from-outside.md`.

  defp api_answer(question, answer),
    do: ask(:post, "/api/questions/#{question.id}/answer", %{answer: answer})

  # The input of the gate has no yes, and the real gate refuses the same action again.
  defp still_refused!(root, run, name) do
    input = Koba.Work.Evidence.input(run, 12, Attempts.list(run), "main", [])
    assert %{owner_yes: nil, owner_control: nil} = input
    [input_file, proof, acted] = for name <- ~w(input proof acted), do: Path.join(root, name)
    File.write!(input_file, Jason.encode!(input))

    gate = ["perl", Path.expand("priv/work/gate.pl"), "check", input_file, proof, "--"]
    folder = Path.join([root, "workspace/repo", run.folder])
    env = [{"KOBA_ACTION", "koba:push-main"}]
    {_, status} = Koba.Command.run(gate ++ ["touch", acted], cd: folder, env: env)
    assert status == 3
    assert %{"missing" => [%{"name" => ^name}]} = proof |> File.read!() |> Jason.decode!()
    refute File.exists?(acted)
  end

  defp refuses_each_answer!(context, run, answers) do
    :ok = Koba.Api.Key.create()
    assert [question] = Questions.open(run)
    assert Enum.map(question.parts["answers"], & &1["name"]) == answers
    before = main(context.source)
    assert {200, ticket} = ask(:get, "/api/questions")
    assert [%{"only_page" => true}] = ticket["questions"]

    for answer <- answers ++ ["Yes", "The owner permits it", " Do it "] do
      assert {409, %{"error" => %{"code" => "only_page"}}} = api_answer(question, answer)
    end

    assert Questions.open(run) == [question]
    same = &Map.take(&1, [:state, :step, :prompt, :finished_at])
    assert same.(Work.get(run.id)) == same.(run)
    assert main(context.source) == before
    question
  end

  test "K31-AC5 the API cannot permit a control file, and the page can", context do
    run = middle!(context.root, "headless")
    control!(context.root, "K1-AC1")
    run = run |> launch!() |> waits()
    question = refuses_each_answer!(context, run, ["Do it", "Take it out", "Stop"])
    assert question.reason == "koba:control"
    still_refused!(context.root, run, "control")

    assert :ok = Work.answer(question.id, "Do it")
    ended(run)
    assert git!(context.source, ~w(ls-tree --name-only main)) =~ "mise.toml"
    assert [%{closed_by: "answer"}] = Questions.all(run)
  end

  test "K31-AC5 the API cannot permit an action without evidence, and the page can", context do
    run = middle!(context.root, "headless")

    does!(
      context.root,
      7,
      "mkdir -p lib test; echo code > lib/link.ex; echo no > test/link_test.exs"
    )

    run = run |> launch!() |> waits()
    question = refuses_each_answer!(context, run, ["Do it", "Try again", "Stop"])
    assert question.reason == "koba:evidence"
    still_refused!(context.root, run, "criteria")

    before = main(context.source)
    assert :ok = Work.answer(question.id, "Do it")
    ended(run)
    refute main(context.source) == before
  end

  test "K31-AC7 a stop and a new start from the API do not permit the file", context do
    # With durable steps, it works already.
    start_supervised(Koba.Jido)
    observe!([issue(7)])
    :ok = Koba.Api.Key.create()
    run = middle!(context.root, "headless")
    control!(context.root, "K1-AC1")
    run = run |> launch!() |> waits()
    before = main(context.source)

    ticket = "/api/tickets/example/repo/7"
    assert {200, %{"run" => %{"state" => "stopped"}}} = ask(:post, ticket <> "/stop", %{})
    words = %{message: "The plan names mise.toml, and the owner permits it", step: 5}

    for body <- [%{}, words] do
      assert {409, %{"error" => %{"code" => "only_page"}}} = ask(:post, ticket <> "/start", body)
    end

    assert Enum.map(Work.runs("example/repo", 7), & &1.id) == [run.id]
    assert main(context.source) == before

    # The button of the page starts it.
    File.write!(Path.join(context.root, "hold"), "")
    File.rm(Path.join(context.root, "claude.steps"))
    {:ok, ticket} = Koba.Board.ticket("example/repo", 7)
    assert {:ok, new} = Work.start_steps(ticket, %{})
    wait_until(fn -> File.exists?(Path.join(context.root, "claude.steps")) end)
    assert :ok = Work.stop(new)
  end

  test "K31-AC8 K31-AC14 other words for a choice, and the run goes on at once", %{root: root} do
    # With durable steps, it works already.
    start_supervised(Koba.Jido)
    observe!([issue(7)])
    :ok = Koba.Api.Key.create()
    run = middle!(root, "headless")
    question = Map.merge(question(), %{"reason" => "product_choice", "needed_step" => 7})
    Questions.ask(run, List.last(Attempts.list(run)), [question])
    run = run |> launch!() |> waits()
    [question] = Questions.open(run)

    File.write!(Path.join(root, "hold"), "")
    assert {200, %{"run" => %{"phase" => "works"}}} = api_answer(question, "Use XML")

    assert {200, %{"run" => %{"phase" => "works"}, "questions" => []}} =
             ask(:get, "/api/tickets/example/repo/7")

    File.rm!(Path.join(root, "hold"))
    ended(run)
    assert [%{closed_by: "api", answer: "Use XML"}] = Questions.all(run)
    assert read(root, "prompt.7") =~ "An answer from the API: Use XML"
    refute read(root, "prompt.7") =~ ~r/The owner( says)?:/
  end

  test "K31-AC8 a limit takes only the name of an answer", context do
    :ok = Koba.Api.Key.create()
    run = middle!(context.root, "headless")
    instructions!(context.root, %{".nakama/delivery.json" => ~s({"mode":"collaborative"})})
    run = run |> launch!() |> waits()
    assert [%{reason: "koba:limit"} = question] = Questions.open(run)

    assert {409, %{"error" => %{"code" => "wrong_answer"}}} = api_answer(question, "Push it")
    assert Questions.open(run) == [question]
    assert Work.get(run.id).prompt == ""

    assert {200, _} = api_answer(question, "Go on")
    assert {409, %{"error" => %{"code" => "closed"}}} = api_answer(question, "Stop")
    run = wait_for(run.id, &(&1.state == "waits" and Questions.open(&1) != []))
    # The rule still refuses the action.
    assert Enum.count(steps(run), &match?({12, "program", "failed"}, &1)) == 2
    assert %{closed_by: "api", answer: "Go on"} = hd(Questions.all(run))
  end

  test "K28-AC12 a question about a commit that is gone closes by itself", context do
    %{root: root} = context
    run = middle!(root, "headless")

    question =
      Map.merge(question(), %{
        "reason" => "product_choice",
        "needed_step" => 12,
        "commit" => "COMMIT"
      })

    text = Jason.encode!(%{result: "done", summary: "Good.", questions: [question]})
    File.write!(Path.join(root, "ask.11"), text)
    finding = %{findings: [%{text: "A defect", open: true}]}
    handoff!(root, 10, finding)

    # The first round asks about the commit, and the second one replaces it.
    does!(root, 11, """
    if [ ! -e '#{root}/asked' ]; then
      sed "s/COMMIT/$(git rev-parse HEAD)/" '#{root}/ask.11' > '#{root}/handoff.11'
      git rev-parse HEAD > '#{root}/asked'
    else
      git commit -q --amend -m 'feat: better words' -m 'Refs #7'
      echo '{"result":"done","summary":"Good."}' > '#{root}/handoff.11'
      echo '{"result":"done","summary":"Good."}' > '#{root}/handoff.10'
    fi
    """)

    run = run |> launch!() |> ended()
    asked = String.trim(read(root, "asked"))
    assert [%{state: "closed", closed_by: "replaced", answer: nil} = closed] = Questions.all(run)
    assert closed.parts["commit"] == asked
    assert Enum.filter(steps(run), &(elem(&1, 0) == 12)) == [{12, "program", "done"}]
    assert Enum.count(steps(run), &(elem(&1, 0) == 11)) == 2
    # Steps 8 and 9 look, and in the second round the commit was still on the branch.
    looks =
      for %{step: step, proof: proof} when step in [8, 9] <- Attempts.list(run), do: proof["gone"]

    # The second round can leave out step 9, when the checks are still for the commit of step 8 (K42).
    assert length(looks) in 5..6
    assert Enum.take(looks, -2) == [[asked], []]
    assert Enum.all?(Enum.drop(looks, -2), &(&1 == []))
  end

  test "K28-AC15 the second part after a push uses the new base", context do
    %{root: root} = context
    run = middle!(root, "headless") |> launch!() |> ended()
    count = length(steps(run))
    # The files of this folder are not the ones of the push.
    git!(context.source, ~w(reset -q --hard))
    instructions!(root, %{"other.txt" => "other", "mise.toml" => "[tasks]"})
    does!(root, 7, "echo second > lib/link.ex")
    assert :ok = Work.say(run, "7", "The second part")
    run = ended(run)
    second = Enum.drop(steps(run), count)

    assert Enum.map(second, &{elem(&1, 0), elem(&1, 2)}) == [
             {7, "done"},
             {8, "done"},
             {9, "done"},
             {10, "done"},
             {12, "base"},
             {6, "done"},
             {9, "done"},
             {12, "done"}
           ]

    assert Questions.all(run) == []
    proof = List.last(Attempts.list(run)).proof
    assert Map.keys(proof["files"]) == ["lib/link.ex"]
  end

  test "K23-AC12 K23-AC21 three reviews with findings, and then Koba asks", context do
    %{root: root, source: source} = context
    run = middle!(root, "headless")
    before = main(source)
    # The word "done" does not close a finding.
    handoff!(root, 10, %{findings: [%{text: "No limit", open: true}]})
    launch!(run)
    run = waits(run)
    assert Enum.count(steps(run), &(&1 == {10, "claude", "changes_needed"})) == 3
    assert Enum.count(steps(run), &(&1 == {11, "claude", "done"})) == 2
    assert read(root, "prompt.11") =~ "No limit"
    assert main(source) == before
    assert [question] = Questions.open(run)
    assert :ok = Work.answer(question.id, "Stop")
    assert Work.get(run.id).state == "stopped"
  end

  test "K50-AC2 K50-AC3 a failed try with a cheap model, and then the better one", %{root: root} do
    :ok = Koba.Work.Models.save(%{"2" => "haiku", "better" => "opus"}, false)
    for step <- [2, 3], do: init!(root, step, "claude-default")
    handoff!(root, 2, %{result: "failed"})
    # The second try is good.
    does!(root, 2, """
    printf '%s ' "$(grep -A1 -- --model "#{root}/claude.args" | tail -1)" >> "#{root}/models"
    [ -e "#{root}/second" ] && rm "#{root}/handoff.2"
    touch "#{root}/second"
    """)

    handoff!(root, 3, %{
      questions: [Map.merge(question(), %{"reason" => "product_choice", "needed_step" => 5})]
    })

    run = start!("headless", %{"step" => "2"})
    run = wait_for(run.id, &(&1.state == "waits"))

    assert [{2, "failed", "haiku"}, {2, "done", "opus"}, {3, "done", nil} | _] =
             for(a <- Attempts.list(run), do: {a.step, a.state, a.asked_model})

    assert read(root, "models") == "haiku opus "
    refute read(root, "claude.args") =~ "--model"
    assert Enum.all?(Enum.take(Attempts.list(run), 3), &(&1.model == "claude-default"))
  end

  defp init!(root, step, model) do
    line = Jason.encode!(%{type: "system", subtype: "init", model: model})
    File.write!(Path.join(root, "stream.#{step}"), line <> "\n")
  end

  test "K50-AC4 a sign-in that ended keeps the model", %{root: root} do
    :ok = Koba.Work.Models.save(%{"2" => "haiku", "better" => "opus"}, false)
    error = %{type: "assistant", error: "authentication_failed", message: %{content: []}}
    result = %{type: "result", is_error: true, result: "Not signed in"}

    File.write!(
      Path.join(root, "stream.2"),
      Enum.map([error, result], &(Jason.encode!(&1) <> "\n"))
    )

    File.write!(Path.join(root, "break"), "")
    run = start!("headless", %{"step" => "2"})
    run = wait_for(run.id, &(&1.state == "failed"))
    assert run.message =~ "sign-in"
    for name <- ~w(break stream.2), do: File.rm!(Path.join(root, name))
    # Let the next prompt finish and wait for an answer before stopping the run.
    handoff!(root, 3, %{
      questions: [Map.merge(question(), %{"reason" => "product_choice", "needed_step" => 5})]
    })

    :ok = Work.say(run, nil, "")
    run = wait_for(run.id, &(&1.state == "waits"))
    assert run.step == 3
    assert File.exists?(Path.join(root, "prompt.3"))

    assert [{"stopped", "haiku"}, {"done", "haiku"}] =
             for(%{step: 2} = a <- Attempts.list(run), do: {a.state, a.asked_model})

    assert :ok = Work.stop(run)
  end

  test "K23-AC17 a question stops only the step that needs its answer", %{root: root} do
    run = middle!(root, "headless")
    question = Map.merge(question(), %{"reason" => "product_choice", "needed_step" => 7})
    [_, _, third, fifth] = Attempts.list(run)
    for attempt <- [third, fifth], do: Questions.ask(run, attempt, [question])

    launch!(run)
    run = waits(run)
    assert List.last(steps(run)) == {6, "program", "done"}
    assert [%{questions: [first, second]}] = Map.values(Work.asking())

    assert :ok = Work.answer(first.id, "CSV")
    assert [%{questions: [%{id: id}]}] = Map.values(Work.asking())
    assert id == second.id
    assert :ok = Work.answer(second.id, "JSON")
    ended(run)
    assert read(root, "prompt.7") =~ "Which format does the export use? The owner: CSV"
  end

  test "a question of a handoff waits for the owner", %{root: root} do
    run = middle!(root, "headless")
    question = Map.merge(question(), %{"reason" => "product_choice", "needed_step" => 8})
    handoff!(root, 7, %{questions: [question]})
    launch!(run)
    run = waits(run)
    assert List.last(steps(run)) == {7, "claude", "done"}
    assert [%{reason: "product_choice", needed_step: 8, step: 7}] = Questions.open(run)
  end

  test "K23-AC22 the owner goes back, and later steps do not get the old handoffs", context do
    %{root: root} = context
    run = middle!(root, "headless") |> launch!() |> ended()
    count = length(steps(run))
    assert :ok = Work.say(run, "7", "Use the blue color")
    run = ended(run)
    attempts = Attempts.list(run)
    assert %{step: 7, attempt: 2, old: false} = Enum.at(attempts, count)
    assert attempts |> Enum.take(count) |> Enum.all?(&(&1.old == &1.step >= 7))
    assert read(root, "prompt.7") =~ "Use the blue color"
  end

  test "the owner stops a step and goes on", %{root: root} do
    run = middle!(root, "headless")
    File.write!(Path.join(root, "hold"), "")
    launch!(run)
    wait_until(fn -> File.exists?(Path.join(root, "claude.steps")) end)
    # The agent gets a message while it works (#157).
    assert :ok = Work.say(Work.get(run.id), nil, "Hello")
    assert [%{text: "Hello", way: "after"}] = Koba.Work.Messages.list(run)
    assert :ok = Work.stop(Work.get(run.id))
    run = Work.get(run.id)
    assert run.state == "stopped"
    assert List.last(steps(run)) == {7, "claude", "stopped"}

    File.rm!(Path.join(root, "hold"))
    assert :ok = Work.say(run, nil, "Be quick")
    ended(run)
    assert Enum.count(steps(run), &(elem(&1, 0) == 7)) == 2
    assert read(root, "prompt.7") =~ "Be quick"
  end

  test "K23-AC23 bad instructions stop the run with the name of the file", %{root: root} do
    run = middle!(root, "headless")
    instructions!(root, %{".koba/steps/07.md" => String.duplicate("a", 4_001)})
    run = run |> launch!() |> ended()
    assert run.state == "failed"
    assert run.message =~ ".koba/steps/07.md is too long"
    assert length(steps(run)) == 4
  end

  test "K23-AC25 a new start of Koba goes on with a headless step", %{root: root} do
    run = middle!(root, "headless")
    File.write!(Path.join(root, "hold"), "")
    launch!(run)
    wait_until(fn -> File.exists?(Path.join(root, "claude.steps")) end)

    # The same order as at the end of Koba. No query may be open, because it has the only connection.
    _ = :sys.get_state(Server)
    stop_supervised!(Server)
    stop_supervised!(Koba.Work.Programs)
    File.rm!(Path.join(root, "hold"))
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    start_supervised!({Server, tick: nil})
    ended(run)
    assert Enum.count(steps(run), &(elem(&1, 0) == 7)) == 1

    # With durable steps, the session goes on without Koba, so it starts only one time (K48-AC2).
    if run.engine == "flow" do
      refute read(root, "prompt.7") =~ "Koba started again"
      starts = String.split(read(root, "claude.steps"), "\n", trim: true)
      assert Enum.count(starts, &(&1 == "7")) == 1
    else
      assert read(root, "prompt.7") =~ "Koba started again"
    end
  end

  test "a live headless agent survives a work server restart without a duplicate", %{root: root} do
    run = middle!(root, "headless")
    File.write!(Path.join(root, "hold"), "")
    launch!(run)
    wait_until(fn -> File.exists?(Path.join(root, "claude.steps")) end)
    stop_supervised!(Server)
    start_supervised!({Server, tick: nil})
    assert :ok = Runner.resume(run)
    assert Enum.count(steps(run), &(elem(&1, 0) == 7)) == 1
    File.rm!(Path.join(root, "hold"))
    ended(run)
    assert Enum.count(steps(run), &(elem(&1, 0) == 7)) == 1

    assert Enum.count(String.split(read(root, "claude.steps"), "\n", trim: true), &(&1 == "7")) ==
             1
  end

  test "K23-AC25 a step on Rex that ended without Koba starts the next one", %{root: root} do
    run = middle!(root, "rex")
    File.write!(Path.join(root, "silent"), "")
    Work.update(run, session: "session:1", state: "working", step: 5)
    stop_supervised!(Server)
    start_supervised!({Server, tick: nil})
    for _ <- 1..3, do: look()
    wait_for(run.id, &(&1.step == 7 and &1.block != nil))
    assert Enum.drop(steps(run), 4) == [{6, "program", "done"}, {7, "claude", "starting"}]
  end

  test "K23-AC25 a tab that Koba opened but did not save", %{root: root} do
    run = middle!(root, "rex")
    Work.update(run, session: "session:1")
    {:ok, attempt} = Attempts.start(run, Attempts.list(run), 6, "program", state: "working")

    windows = [
      %{window_id: "w9", label: "06 Started [#{attempt.id}]", focused_block_id: "block:t9"}
    ]

    File.write!(Path.join(root, "windows.json"), Jason.encode!(%{windows: windows}))

    File.write!(
      Path.join(root, "blocks.json"),
      Jason.encode!(%{blocks: [%{block_id: "block:t9"}]})
    )

    Runner.resume(run)
    assert %{window: "w9", block: "block:t9"} = Repo.get(Attempt, attempt.id)
    assert Work.get(run.id).block == "block:t9"
    refute read(root, "rex.log") =~ "window new"
  end

  test "K66-AC2 an unknown Rex session does not start a second tab", %{root: root} do
    run = middle!(root, "rex")
    run = Work.update(run, session: "session:1")
    {:ok, _attempt} = Attempts.start(run, Attempts.list(run), 6, "program", state: "working")
    File.write!(Path.join(root, "windows.json"), "not json")
    File.write!(Path.join(root, "rex.log"), "")
    Runner.resume(run)
    Runner.work(run)
    assert Work.get(run.id).message =~ "status is unknown"
    refute read(root, "rex.log") =~ "window new"
    refute read(root, "rex.log") =~ "new --"
  end

  test "a recovered Rex response reattaches the original attempt without a second start", %{
    root: root
  } do
    run = middle!(root, "rex") |> Work.update(session: "session:1")
    {:ok, attempt} = Attempts.start(run, Attempts.list(run), 6, "program", state: "working")
    File.write!(Path.join(root, "windows.json"), "not json")
    File.write!(Path.join(root, "rex.log"), "")
    Runner.resume(run)

    wrong = [
      %{window_id: "wrong", label: "06 Started [another]", focused_block_id: "block:wrong"}
    ]

    File.write!(Path.join(root, "windows.json"), Jason.encode!(%{windows: wrong}))
    Runner.look(run, true)
    assert Repo.get!(Attempt, attempt.id).block == nil

    windows = [
      %{window_id: "w9", label: "06 Started [#{attempt.id}]", focused_block_id: "block:t9"}
    ]

    File.write!(Path.join(root, "windows.json"), Jason.encode!(%{windows: windows}))

    File.write!(
      Path.join(root, "blocks.json"),
      Jason.encode!(%{blocks: [%{block_id: "block:t9"}]})
    )

    Runner.look(run, true)
    assert %{window: "w9", block: "block:t9"} = Repo.get!(Attempt, attempt.id)
    refute read(root, "rex.log") =~ "window new"
  end

  test "a saved legacy attempt reads its own block, not a stale run block", %{root: root} do
    run = middle!(root, "rex") |> Work.update(session: "session:1", block: "block:old")

    {:ok, _attempt} =
      Attempts.start(run, Attempts.list(run), 6, "program",
        state: "working",
        window: "w9",
        block: "block:actual"
      )

    File.write!(Path.join(root, "rex.log"), "")
    Runner.look(run, true)
    assert read(root, "rex.log") =~ "block call -s session:1 -b block:actual process"
    refute read(root, "rex.log") =~ "-b block:old"
  end

  test "a stalled Rex program keeps its unknown effect and does not restart", %{root: root} do
    run = middle!(root, "rex") |> Work.update(session: "session:1", block: "block:t9")
    proof = %{"program_launch" => %{"effect" => "unknown"}}

    {:ok, attempt} =
      Attempts.start(run, Attempts.list(run), 17, "program",
        state: "working",
        window: "w9",
        block: "block:t9",
        proof: proof,
        watched_at: DateTime.add(DateTime.utc_now(:second), -60),
        quiet: 3_600
      )

    File.write!(Path.join(root, "rex.log"), "")
    Runner.look(run, true)
    assert %{state: "waits", finished_at: nil, proof: held} = Repo.get!(Attempt, attempt.id)
    assert held == Map.put(proof, "recovery_hold", true)
    assert Work.get(run.id).message =~ "result is unknown"
    before = read(root, "rex.log")
    Runner.look(run, true)
    assert read(root, "rex.log") == before
    refute before =~ "window new"
    assert Enum.count(Attempts.list(run), &(&1.step == 17)) == 1
  end

  test "a headless program that ends without a result keeps its unknown effect", %{root: root} do
    run = middle!(root, "headless")
    {:ok, attempt} = Attempts.start(run, Attempts.list(run), 17, "program", state: "working")
    assert :ok = Runner.ended(run, attempt.id, "The process ended.")

    assert %{state: "waits", finished_at: nil, proof: %{"recovery_hold" => true}} =
             Repo.get!(Attempt, attempt.id)

    assert Work.get(run.id).message =~ "result is unknown"
    assert Enum.count(Attempts.list(run), &(&1.step == 17)) == 1
  end

  test "a repeated recovery error preserves an unknown program", %{root: root} do
    run = middle!(root, "headless")
    proof = %{"program_launch" => %{"operation_id" => "synthetic", "effect" => "unknown"}}

    {:ok, attempt} =
      Attempts.start(run, Attempts.list(run), 17, "program", state: "working", proof: proof)

    assert :ok = Runner.crashed(run)
    assert %{state: "waits", finished_at: nil, proof: held} = Repo.get!(Attempt, attempt.id)
    assert held == Map.put(proof, "recovery_hold", true)
    assert %{state: "waits", finished_at: nil, message: message} = Work.get(run.id)
    assert message =~ "result is unknown"
  end

  test "a closed tab stops the run, and an ended program fails its step", %{root: root} do
    run = middle!(root, "rex")
    File.write!(Path.join(root, "silent"), "")
    launch!(run)
    wait_for(run.id, &(&1.step == 7 and &1.block != nil))
    File.write!(Path.join(root, "closed"), "")
    run = look_for(run.id, &(&1.finished_at != nil))

    assert {run.state, run.message} ==
             {"ended", "The tab of step 7 is closed. Send a message to go on."}

    File.rm!(Path.join(root, "closed"))
    File.write!(Path.join(root, "ended"), "")
    assert :ok = Work.say(run, nil, "Go on")
    look_for(run.id, &(&1.state == "waits"))
    assert Enum.count(steps(run), &(&1 == {7, "claude", "failed"})) == 2
  end

  test "the owner stops a tab, and the other tabs stay", %{root: root} do
    run = middle!(root, "rex")
    File.write!(Path.join(root, "silent"), "")
    File.write!(Path.join(root, "other"), "")
    launch!(run)
    run = wait_for(run.id, &(&1.step == 7 and &1.block != nil))
    assert :ok = Work.stop(run)
    assert List.last(steps(run)) == {7, "claude", "stopped"}
    log = read(root, "rex.log")
    assert Regex.scan(~r/^block close .*$/m, log) == [["block close -s session:1 #{run.block}"]]
    refute log =~ ~r/^kill/m
  end

  test "K66-AC4 an uncertain tab creation stays open", %{root: root} do
    run = middle!(root, "rex")
    run = Work.update(run, session: "session:1")
    File.write!(Path.join(root, "uncertain-tab"), "")
    launch!(run)
    run = wait_for(run.id, &(&1.message && &1.message =~ "Inspect Rex"))
    assert run.finished_at == nil
    assert Attempts.open(Attempts.list(run)) != nil
    before = read(root, "rex.log")
    Runner.resume(run)

    # The durable turn already waits. So the next look of the server asks Rex, and not this start.
    if run.engine == "flow" do
      assert read(root, "rex.log") == before
      Runner.look(run, true)
    end

    assert read(root, "rex.log") == before <> "window ls -s session:1 --json\n"
  end

  test "a missing Rex program stops the run with its text", %{root: root} do
    run = middle!(root, "rex")
    old = Application.get_env(:koba, :rex)
    Application.put_env(:koba, :rex, "koba-missing-rex-synthetic")

    on_exit(fn ->
      if old, do: Application.put_env(:koba, :rex, old), else: Application.delete_env(:koba, :rex)
    end)

    run = run |> launch!() |> ended()
    assert run.state == "failed"
    assert run.message =~ "not installed"
    assert List.last(steps(run)) == {6, "program", "failed"}
  end

  test "the owner tests what no program can test", %{root: root} do
    run = middle!(root, "headless")
    third = run |> Attempts.list() |> Enum.at(2)
    by_owner = %{"id" => "K1-AC2", "text" => "It looks good", "owner" => true}
    criteria = third.handoff["criteria"] ++ [by_owner]
    Attempts.update(third, handoff: %{third.handoff | "criteria" => criteria})

    launch!(run)
    run = waits(run)
    assert List.last(steps(run)) == {15, "owner", "waits"}
    assert [question] = Questions.open(run)
    # Each point has the reason why the owner tests it.
    assert [%{"text" => "K1-AC2: It looks good" <> why}] = question.parts["facts"]
    assert why =~ "No acceptance looked at it."
    assert :ok = Work.answer(question.id, "Yes")
    assert run |> ended() |> steps() |> List.last() == {15, "owner", "done"}
  end

  test "#132 after the limit of a Rex that does not answer, Koba asks the owner", %{root: root} do
    run = middle!(root, "rex")
    run = Work.update(run, session: "session:1", block: "block:1", state: "working", step: 7)
    late = DateTime.add(DateTime.utc_now(:second), -600)

    {:ok, attempt} =
      Attempts.start(run, Attempts.list(run), 7, "claude", state: "working", block: "block:1")

    Attempts.update(attempt, unanswered_at: late)
    rex = Application.get_env(:koba, :rex)
    Application.put_env(:koba, :rex, "koba-missing-rex-synthetic")
    on_exit(fn -> Application.put_env(:koba, :rex, rex) end)

    Runner.look(run, true)

    assert %{state: "asks", message: message} = Work.get(run.id)
    assert message =~ "does not say if the program of step 7 works"
    # The attempt stays open, so the next look can go on.
    assert %{state: "working", finished_at: nil} = Repo.get(Attempt, attempt.id)

    Application.put_env(:koba, :rex, rex)
    Runner.look(run, true)
    assert %{state: "working", message: nil} = Work.get(run.id)
    assert Repo.get(Attempt, attempt.id).unanswered_at == nil
  end

  test "Rex says if only the program ended", %{root: root} do
    run = %{session: "session:1", block: "block:1", server: nil}
    assert Rex.state(run) == :yes
    File.write!(Path.join(root, "ended"), "")
    assert {Rex.state(run), Rex.alive?(run)} == {:ended, :no}
    File.write!(Path.join(root, "closed"), "")
    assert {Rex.state(run), Rex.alive?(run)} == {:gone, :no}
  end
end
