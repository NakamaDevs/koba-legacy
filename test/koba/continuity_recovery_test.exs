defmodule Koba.ContinuityRecoveryTest do
  @moduledoc "A restart or a reconnect. See `docs/specs/k66-agent-continuity.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture

  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempt, Attempts, Questions, Runner, Server}

  @moduletag :capture_log

  setup do
    root = agents!()

    Application.put_env(:koba, :read_ticket, fn _, _, _ ->
      {:ok, %{title: "Search", body: "Add a search.", comments: []}}
    end)

    on_exit(fn ->
      Application.delete_env(:koba, :read_ticket)
      Application.delete_env(:koba, :work_limits)
    end)

    %{root: root}
  end

  defp run!(root, changes \\ []) do
    now = DateTime.utc_now(:second)

    run =
      Repo.insert!(
        struct!(
          %Work.Run{
            id: Ecto.UUID.generate(),
            repository: "example/repo",
            number: "7",
            title: "Search",
            place: "rex",
            mode: "steps",
            state: "working",
            session: "session:1",
            clone: Path.join(root, "workspace/repo"),
            folder: ".worktrees/GH-7-search",
            branch: "feat/GH-7-search",
            started_at: now,
            changed_at: now
          },
          changes
        )
      )

    for step <- [1, 2, 3, 5], reduce: [] do
      attempts ->
        handoff = %{"result" => "done", "summary" => "Good.", "decisions" => []}
        fields = [state: "done", handoff: handoff, finished_at: now]
        {:ok, attempt} = Attempts.start(run, attempts, step, "claude", fields)
        attempts ++ [attempt]
    end

    File.write!(Path.join(root, "rex.log"), "")
    run
  end

  defp open!(run, step, kind, fields \\ []) do
    {:ok, attempt} =
      Attempts.start(run, Attempts.list(run), step, kind, [state: "working"] ++ fields)

    attempt
  end

  defp tabs!(root, tabs) do
    windows =
      for {window, label, block} <- tabs,
          do: %{window_id: window, label: label, focused_block_id: block}

    File.write!(Path.join(root, "windows.json"), Jason.encode!(%{windows: windows}))
  end

  defp panes!(root, blocks) do
    blocks = for block <- blocks, do: %{block_id: block}
    File.write!(Path.join(root, "blocks.json"), Jason.encode!(%{blocks: blocks}))
  end

  defp untouched!(root) do
    refute read(root, "rex.log") =~ ~r/^(send|send-key|new|window new|block close|kill) /m
  end

  test "K66-AC5 two tabs with the same name stay candidates", %{root: root} do
    run = run!(root)
    attempt = open!(run, 6, "program")
    label = "06 Started [#{attempt.id}]"
    tabs!(root, [{"w8", label, "block:t8"}, {"w9", label, "block:t9"}])
    Runner.resume(run)
    message = Work.get(run.id).message
    assert message =~ "w8"
    assert message =~ "w9"
    assert Repo.get!(Attempt, attempt.id).block == nil
    untouched!(root)
  end

  test "K66-AC5 a second pane makes the tab ambiguous", %{root: root} do
    run = run!(root)
    attempt = open!(run, 6, "program")
    tabs!(root, [{"w9", "06 Started [#{attempt.id}]", "block:mine"}])
    panes!(root, ["block:t9", "block:mine"])
    Runner.resume(run)
    message = Work.get(run.id).message
    assert message =~ "block:t9"
    assert message =~ "block:mine"
    assert Repo.get!(Attempt, attempt.id).block == nil
    untouched!(root)
  end

  test "K66-AC5 a stop during the search does not close the candidate", %{root: root} do
    run = run!(root)
    attempt = open!(run, 6, "program")
    tabs!(root, [{"w9", "06 Started [#{attempt.id}]", "block:t9"}])
    panes!(root, ["block:t9"])
    File.write!(Path.join(root, "slow"), "")
    task = Task.async(fn -> Runner.resume(run) end)
    wait_until(fn -> read(root, "rex.log") =~ "window ls" end)
    now = DateTime.utc_now(:second)
    Attempts.update(attempt, state: "stopped", finished_at: now)
    Work.update(run, state: "stopped", finished_at: now)
    File.rm!(Path.join(root, "slow"))
    Task.await(task)
    untouched!(root)
  end

  test "K66-AC5 a stop closes the pane of the attempt, not an older one", %{root: root} do
    run = run!(root, block: "block:old")
    open!(run, 7, "claude", window: "w9", block: "block:actual")
    assert :ok = Work.stop(run)
    assert read(root, "rex.log") =~ "block close -s session:1 block:actual"
    refute read(root, "rex.log") =~ "block:old"
  end

  for {engine, place} <- [{"runner", "headless"}, {"flow", "headless"}] do
    test "K66-AC6 an unknown release is not repeated, engine #{engine}", %{root: root} do
      run = run!(root, place: unquote(place), engine: unquote(engine), session: nil)

      proof = %{
        "program_launch" => %{
          "effect" => "unknown",
          "programs" => [%{"part" => ".", "command" => "release-old"}]
        }
      }

      attempt = open!(run, 16, "program", proof: proof)
      # The new instructions name another program.
      instructions!(root, %{".koba/steps/16.md" => "Program: release-new"})
      if run.engine == "flow", do: Runner.work(run), else: Runner.resume(run)
      if run.engine == "flow", do: Runner.work(run), else: Runner.resume(run)
      assert %{state: "waits", finished_at: nil, proof: ^proof} = Repo.get!(Attempt, attempt.id)
      assert [%{reason: "koba:unsure"}] = Questions.open(run)
      assert Enum.count(Attempts.list(run), &(&1.step == 16)) == 1
    end
  end

  test "K66-AC7 an answer before a stop starts one next step", %{root: root} do
    File.write!(Path.join(root, "silent"), "")
    run = run!(root)
    # Koba takes an answer only when the worktree of the run is there (K55).
    worktree!(run)
    last = List.last(Attempts.list(run))

    Questions.ask_koba(run, last, "limit", 6, %{
      "question" => "Go on?",
      "answers" => [%{"name" => "Go on", "result" => "Koba goes on.", "can_undo" => true}],
      "recommended" => %{"answer" => "Go on", "reason" => "It is synthetic."}
    })

    Work.update(run, state: "waits")
    [question] = Questions.open(run)
    stop_supervised!(Server)
    start_supervised!({Server, tick: nil}, restart: :temporary)
    wait_until(fn -> Task.Supervisor.children(Koba.Work.Programs) == [] end)
    # The answer is in the database, and then no worker can start.
    stop_supervised!(Koba.Work.Programs)
    catch_exit(Work.answer(question.id, "Go on"))
    assert Questions.get(question.id).state == "answered"
    assert length(Attempts.list(run)) == 4
    stop_supervised(Server)

    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    start_supervised!({Server, tick: nil})
    wait_for(run.id, &(&1.step == 7 and &1.block != nil))
    stop_supervised!(Server)
    start_supervised!({Server, tick: nil})
    wait_until(fn -> :sys.get_state(Server).runners == %{} end)
    assert for(a <- Attempts.list(run), a.step in [6, 7], do: a.step) == [6, 7]
  end

  test "K66-AC8 a lost first launch gets a reason after the time limit", %{root: root} do
    Application.put_env(:koba, :work_limits, %{rex: 0})
    run = run!(root, session: nil)
    attempt = open!(run, 6, "program", proof: %{"rex_launch" => "claimed"})
    look()
    run = wait_for(run.id, &(&1.state == "asks"))
    assert run.message =~ "Koba has no saved session"
    assert run.finished_at == nil

    assert %{finished_at: nil, block: nil, unanswered_at: %DateTime{}} =
             Repo.get!(Attempt, attempt.id)

    assert Map.has_key?(Work.asking(), {"example/repo", "7"})
    untouched!(root)
  end

  test "K66-AC8 the known worker goes on after the hold", %{root: root} do
    Application.put_env(:koba, :work_limits, %{rex: 0})
    run = run!(root)
    attempt = open!(run, 7, "claude", proof: %{"rex_launch" => "claimed"})
    File.write!(Path.join(root, "windows.json"), "not json")
    Runner.look(run, true)
    assert %{state: "asks", message: message} = Work.get(run.id)
    assert message =~ "status is unknown"
    panes!(root, ["block:t9"])
    # The name of the step comes from Koba, so the test takes it from there.
    label = Attempts.label(Attempts.list(run), attempt)
    tabs!(root, [{"w9", "#{label} [#{attempt.id}]", "block:t9"}])
    Runner.look(run, true)
    Runner.look(run, true)
    assert %{state: "working", message: nil, block: "block:t9"} = Work.get(run.id)
    assert %{block: "block:t9", unanswered_at: nil} = Repo.get!(Attempt, attempt.id)
    assert length(Attempts.list(run)) == 5
    untouched!(root)
  end
end
