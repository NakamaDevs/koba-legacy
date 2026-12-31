defmodule Koba.Flow.EngineTest do
  @moduledoc "A step goes on when Koba stops. See `docs/specs/k48-durable-steps.md`."
  use ExUnit.Case, async: false

  import Koba.AgentFixture
  import Koba.StepsFixture

  alias Koba.{Command, Repo, Work}
  alias Koba.Work.{Attempts, Questions, Runner, Server}

  @moduletag timeout: 300_000

  setup do
    committed!()
    %{root: durable!()}
  end

  defp touch!(root, name), do: File.write!(Path.join(root, name), "")
  defp works(run, step), do: wait_for(run.id, &(&1.step == step and &1.state == "working"))
  defp count(run, step), do: Enum.count(steps(run), &(elem(&1, 0) == step))

  # As a stop of the computer: also the keeper of the program and all its children end.
  defp power_off!(run) do
    [folder] = processes(run)
    keeper = folder |> Path.join("claim") |> File.read!()
    File.write!(Path.join(folder, "closed"), "")
    off!()
    {_, 0} = Command.run(["kill", "-9", keeper])
    # run.pl ends the tree of the program, and nothing writes a status.
    # `Command.run` starts a program with the folder in its words, and the `pgrep` of Linux finds this
    # program too. So `pgrep` starts directly here.
    wait_until(fn -> elem(System.cmd("pgrep", ["-f", Path.dirname(folder)]), 1) == 1 end)
    refute File.exists?(Path.join(folder, "status"))
  end

  test "the setting is off, so a new run has the present runner" do
    Application.put_env(:koba, :durable_steps, false)
    assert Koba.Flow.Engine.new() == "runner"
    assert %Work.Run{}.engine == "runner"
  end

  # The session or the program of this step waits while the file `wait` is there.
  defp slow!(root, step) do
    path = Path.join(root, "do.#{step}")
    text = if File.exists?(path), do: File.read!(path), else: ""
    touch!(root, "wait")
    wait = ~s(touch "#{root}/in"; while [ -e "#{root}/wait" ]; do sleep 0.05; done)
    File.write!(path, text <> "\n" <> wait <> "\n")
  end

  defp inside!(root), do: wait_until(fn -> File.exists?(Path.join(root, "in")) end)

  defp done!(run) do
    [folder] = processes(run)
    wait_until(fn -> File.exists?(Path.join(folder, "status")) end)
  end

  for step <- [7, 10] do
    test "K48-AC2 the session of step #{step} ends while Koba is off", %{root: root} do
      run = middle!(root)
      slow!(root, unquote(step))
      launch!(run)
      inside!(root)
      off!()
      File.rm!(Path.join(root, "wait"))
      done!(run)
      on!()
      ended(run)
      assert count(run, unquote(step)) == 1
      assert Enum.count(lines(root, "claude.steps"), &(&1 == "#{unquote(step)}")) == 1
      assert Enum.all?(steps(run), &(elem(&1, 2) == "done"))
    end
  end

  test "K48-AC2 a session works before, during, and after a stop of Koba", %{root: root} do
    run = middle!(root)
    slow!(root, 7)
    launch!(run)
    inside!(root)
    [folder] = processes(run)
    keeper = File.read!(Path.join(folder, "claim"))

    # Three starts of Koba, one after the other.
    for _ <- 1..3 do
      off!()
      on!()
    end

    assert {_, 0} = Command.run(["kill", "-0", keeper])
    File.rm!(Path.join(root, "wait"))
    ended(run)
    assert lines(root, "claude.steps") == ["7", "10"]
    assert count(run, 7) == 1
  end

  test "K48-AC2 the checks end while Koba is off", %{root: root} do
    run = middle!(root)
    touch!(root, "hold.mise")
    launch!(run)
    wait_until(fn -> lines(root, "mise.log") != [] end)
    works(run, 9)
    off!()
    File.rm!(Path.join(root, "hold.mise"))
    done!(run)
    on!()
    ended(run)
    assert count(run, 9) == 1
    assert lines(root, "mise.log") == ["run checks"]
  end

  test "K48-AC2 a step that waits for a place keeps its turn through a new start", %{root: root} do
    measure = Application.get_env(:koba, :work_measure)
    on_exit(fn -> Application.put_env(:koba, :work_measure, measure) end)
    Application.put_env(:koba, :work_measure, %{load: 9_999.0, processor: 100})
    run = middle!(root)
    launch!(run)
    wait_until(fn -> Work.get(run.id).queued_at != nil end)
    off!()
    on!()
    look()
    assert %{step: 9, queued_at: %DateTime{}} = Work.get(run.id)
    assert count(run, 9) == 0

    Application.put_env(:koba, :work_measure, measure)

    wait_until(fn ->
      look()
      count(run, 9) == 1
    end)

    ended(run)
    assert lines(root, "mise.log") == ["run checks"]
  end

  # A program of the repository that acts, for example a release.
  defp acts!(root) do
    touch!(root, "wait")

    program =
      ~s(echo released >> "#{root}/acts"; touch "#{root}/in"; ) <>
        ~s(while [ -e "#{root}/wait" ]; do sleep 0.05; done)

    middle!(root, "headless", %{".koba/steps/17.md" => "Program: #{program}"})
  end

  test "K48-AC3 an action goes on without Koba, and occurs one time", %{root: root} do
    run = acts!(root)
    launch!(run)
    inside!(root)
    off!()
    File.rm!(Path.join(root, "wait"))
    done!(run)
    on!()
    ended(run)
    assert lines(root, "acts") == ["released"]
    assert List.last(steps(run)) == {17, "program", "done"}
  end

  test "K48-AC4 after a stop of the computer, only the owner knows if an action is done",
       context do
    root = context.root
    run = acts!(root)
    launch!(run)
    inside!(root)
    power_off!(run)
    on!()
    wait_for(run.id, &(&1.state == "waits"))
    assert [%{reason: "koba:unsure"} = question] = Questions.open(run)
    assert question.parts["recommended"]["answer"] == "Stop"
    refute Koba.Work.Permission.answer?(question)
    assert lines(root, "acts") == ["released"]

    # Another start does not start the program and does not ask again.
    off!()
    on!()
    _ = :sys.get_state(Server)
    assert [_] = Questions.open(run)

    assert :ok = Work.answer(question.id, "It is done")
    run = ended(run)
    assert run.state == "waits"
    assert lines(root, "acts") == ["released"]
    assert List.last(steps(run)) == {17, "program", "done"}
  end

  for engine <- ~w(runner flow) do
    test "K66-AC6 #{engine} holds a lost external effect after instructions change", %{root: root} do
      run = acts!(root) |> Work.update(engine: unquote(engine))
      launch!(run)
      inside!(root)
      attempt = List.last(Attempts.list(run))
      launch = attempt.proof["program_launch"]
      assert launch["operation_id"] == attempt.id
      assert launch["effect"] == "unknown"
      assert Enum.any?(launch["programs"], &String.contains?(&1["command"], "released"))
      if unquote(engine) == "flow", do: power_off!(run), else: off!()
      instructions!(root, %{".koba/steps/17.md" => "Program: koba:report"})
      File.rm!(Path.join(root, "wait"))
      on!()
      wait_for(run.id, &(&1.state == "waits"))
      assert [%{reason: "koba:unsure"}] = Questions.open(run)
      assert lines(root, "acts") == ["released"]
      assert length(Enum.filter(Attempts.list(run), &(&1.step == 17))) == 1
      assert List.last(Attempts.list(run)).proof["program_launch"] == launch
    end
  end

  test "K66-AC6 a live runner survives a work-server restart without a second effect", %{
    root: root
  } do
    run = acts!(root) |> Work.update(engine: "runner")
    launch!(run)
    inside!(root)
    stop_supervised!(Server)
    start_supervised!({Server, tick: nil})
    assert :ok = Runner.resume(run)
    assert Questions.open(run) == []
    assert lines(root, "acts") == ["released"]
    File.rm!(Path.join(root, "wait"))
    ended(run)
    assert lines(root, "acts") == ["released"]
    assert Enum.count(Attempts.list(run), &(&1.step == 17)) == 1
  end

  test "K66-AC6 a pinned read with the same source can retry without a question", %{root: root} do
    run = middle!(root) |> Work.update(engine: "runner", folder: ".")
    source = Koba.GitFixture.git!(run.clone, ["rev-parse", "HEAD"]) |> String.trim()
    id = Ecto.UUID.generate()
    programs = [{".", "koba:report"}]
    provisional = %Koba.Work.Attempt{id: id, step: 20}
    [_, _, script | _] = Work.program_command(run, provisional, "main", %{}, programs)
    digest = :crypto.hash(:sha256, script) |> Base.encode16(case: :lower)

    descriptor = %{
      "operation_id" => id,
      "state" => "claimed",
      "effect" => "read",
      "programs" => [%{"part" => ".", "command" => "koba:report"}],
      "acting" => [],
      "source" => %{
        "repository" => run.repository,
        "branch" => run.branch,
        "clone" => run.clone,
        "folder" => run.folder,
        "server" => nil,
        "revision" => source,
        "default_branch" => "main"
      },
      "implementation" => digest,
      "input" =>
        :crypto.hash(
          :sha256,
          :erlang.term_to_binary(
            Koba.Work.Evidence.input(run, 20, Attempts.list(run), "main", []),
            [:deterministic]
          )
        )
        |> Base.encode16(case: :lower)
    }

    {:ok, attempt} =
      Attempts.start(run, Attempts.list(run), 20, "program",
        id: id,
        state: "working",
        proof: %{"program_launch" => descriptor}
      )

    assert :ok = Runner.resume(run)

    assert %Koba.Work.Attempt{finished_at: %DateTime{}, state: "done"} =
             Repo.get!(Koba.Work.Attempt, attempt.id)

    assert Questions.open(run) == []
  end

  test "K48-AC4 the owner starts the action again", %{root: root} do
    run = acts!(root)
    launch!(run)
    inside!(root)
    launch = List.last(Attempts.list(run)).proof["program_launch"]
    power_off!(run)
    on!()
    wait_for(run.id, &(&1.state == "waits"))
    [question] = Questions.open(run)
    File.rm!(Path.join(root, "wait"))
    assert :ok = Work.answer(question.id, "Do it again")
    ended(run)
    assert lines(root, "acts") == ["released", "released"]
    assert Enum.take(steps(run), -2) == [{17, "program", "failed"}, {17, "program", "done"}]
    assert Enum.at(Attempts.list(run), -2).proof["program_launch"] == launch
  end

  test "K48-AC3 a stop of the computer in the middle of a push gives one push", %{root: root} do
    run = middle!(root)
    touch!(root, "wait")
    hook = Path.join(root, "source/.git/hooks/post-receive")
    File.mkdir_p!(Path.dirname(hook))

    File.write!(hook, """
    #!/bin/sh
    cat >> "#{root}/pushes"
    touch "#{root}/in"; while [ -e "#{root}/wait" ]; do sleep 0.05; done
    """)

    File.chmod!(hook, 0o755)
    launch!(run)
    inside!(root)
    power_off!(run)
    File.rm!(Path.join(root, "wait"))
    on!()
    ended(run)
    assert [_] = lines(root, "pushes")
    assert List.last(steps(run)) == {12, "program", "done"}
    assert count(run, 12) == 1
    # Koba reads the destination and does not start a second program.
    assert [_] = processes(run)
    assert List.last(Attempts.list(run)).proof["reconciled"] == true
  end

  test "a destination without the original commit does not prove a push", %{root: root} do
    run = middle!(root)
    source = Path.join(root, "source")
    previous = Koba.GitFixture.git!(source, ["rev-parse", "refs/heads/main"]) |> String.trim()
    touch!(root, "wait")
    hook = Path.join(source, ".git/hooks/post-receive")
    File.mkdir_p!(Path.dirname(hook))

    File.write!(
      hook,
      "#!/bin/sh\ncat >> \"#{root}/pushes\"\ntouch \"#{root}/in\"; while [ -e \"#{root}/wait\" ]; do sleep 0.05; done\n"
    )

    File.chmod!(hook, 0o755)
    launch!(run)
    inside!(root)
    power_off!(run)
    File.rm!(Path.join(root, "wait"))
    Koba.GitFixture.git!(source, ["update-ref", "refs/heads/main", previous])
    on!()
    wait_for(run.id, &(&1.state == "waits"))
    assert [%{reason: "koba:unsure"}] = Questions.open(run)
    assert [_] = lines(root, "pushes")
    assert [_] = processes(run)
    refute List.last(Attempts.list(run)).proof["reconciled"]
  end

  test "a matching destination without the original gate is not proof", %{root: root} do
    run = middle!(root)
    source = Path.join(root, "source")
    touch!(root, "wait")
    hook = Path.join(source, ".git/hooks/post-receive")
    File.mkdir_p!(Path.dirname(hook))

    File.write!(
      hook,
      "#!/bin/sh\ncat >> \"#{root}/pushes\"\ntouch \"#{root}/in\"; while [ -e \"#{root}/wait\" ]; do sleep 0.05; done\n"
    )

    File.chmod!(hook, 0o755)
    launch!(run)
    inside!(root)
    attempt = List.last(Attempts.list(run))
    power_off!(run)
    File.rm!(Path.join(root, "wait"))
    File.rm!(Path.join([Work.home(), ".koba/runs", run.id, attempt.id, "proof.json"]))
    on!()
    wait_for(run.id, &(&1.state == "waits"))
    assert [%{reason: "koba:unsure"}] = Questions.open(run)
    assert [_] = lines(root, "pushes")
    assert [_] = processes(run)
    refute List.last(Attempts.list(run)).proof["reconciled"]
  end

  test "K48-AC5 a question waits through a new start, and two answers start one step", context do
    root = context.root
    run = middle!(root)
    question = Map.merge(question(), %{"reason" => "product_choice", "needed_step" => 8})
    handoff = root |> read("handoff.7") |> Jason.decode!() |> Map.put("questions", [question])
    File.write!(Path.join(root, "handoff.7"), Jason.encode!(handoff))
    launch!(run)
    wait_for(run.id, &(&1.state == "waits"))
    assert [asked] = Questions.open(run)
    off!()
    on!()
    _ = :sys.get_state(Server)
    assert [_] = Questions.open(run)

    results = Enum.map(1..2, fn _ -> Task.async(fn -> Work.answer(asked.id, "CSV") end) end)
    assert [{:error, _}, :ok] = results |> Task.await_many(30_000) |> Enum.sort(:desc)
    ended(run)
    assert count(run, 8) == 1
    assert Enum.all?(steps(run), &(elem(&1, 2) == "done"))
  end

  # `count` grows when Koba shows the same notification again.
  defp notices, do: for(n <- Koba.Notices.open(20), do: {n.kind, n.count})

  test "K48-AC7 a question gives one notification, also after two starts of Koba", %{root: root} do
    run = middle!(root)
    question = Map.merge(question(), %{"reason" => "product_choice", "needed_step" => 8})
    handoff = root |> read("handoff.7") |> Jason.decode!() |> Map.put("questions", [question])
    File.write!(Path.join(root, "handoff.7"), Jason.encode!(handoff))
    launch!(run)
    wait_for(run.id, &(&1.state == "waits"))
    wait_until(fn -> notices() == [{"question", 1}] end)

    for _ <- 1..2 do
      off!()
      on!()
      # The run looks again, and finds the same open question.
      Runner.go(Work.get(run.id))
      look()
      _ = :sys.get_state(Server)
    end

    assert Work.get(run.id).turn > 1
    assert notices() == [{"question", 1}]
  end

  test "K48-AC7 a slow command gives one notification, also after two starts of Koba", %{
    root: root
  } do
    run = middle!(root)
    slow!(root, 7)
    launch!(run)
    inside!(root)
    attempt = List.last(Attempts.list(run))
    file = Path.join([Work.home(), ".koba/runs", run.id, attempt.id, "events.jsonl"])
    line = %{event: "slow", text: "One command is slow.", at: System.os_time(:second)}
    File.write!(file, Jason.encode!(line) <> "\n", [:append])

    # Koba reads this line at the end of a headless step.
    for _ <- 1..2 do
      off!()
      on!()
    end

    File.rm!(Path.join(root, "wait"))
    ended(run)
    slow = for %{key: "slow:" <> _} = notice <- Repo.all(Koba.Notices.Notice), do: notice
    assert [%{count: 1, text: "Step 7: One command is slow."}] = slow
  end

  test "K48-AC5 an answer in the database before a stop is not lost", %{root: root} do
    run = middle!(root)
    question = Map.merge(question(), %{"reason" => "product_choice", "needed_step" => 8})
    handoff = root |> read("handoff.7") |> Jason.decode!() |> Map.put("questions", [question])
    File.write!(Path.join(root, "handoff.7"), Jason.encode!(handoff))
    launch!(run)
    wait_for(run.id, &(&1.state == "waits"))
    [asked] = Questions.open(run)
    _ = :sys.get_state(Server)
    # Koba stops after this, and before the run goes on.
    :go = Runner.answer(asked, "CSV")
    off!()
    on!()
    ended(run)
    assert count(run, 8) == 1
  end

  test "K48-AC6 the owner stops a step, and its program ends", %{root: root} do
    run = middle!(root)
    slow!(root, 7)
    launch!(run)
    inside!(root)
    [folder] = processes(run)
    off!()
    on!()
    wait_until(fn -> Koba.Work.get(run.id).turn > 0 end)
    assert :ok = Work.stop(run)
    assert File.read!(Path.join(folder, "status")) == "143"
    assert List.last(steps(run)) == {7, "claude", "stopped"}
    assert Work.get(run.id).state == "stopped"

    File.rm!(Path.join(root, "wait"))
    assert :ok = Work.say(Work.get(run.id), nil, "Go on")
    ended(run)
    assert {7, "claude", "done"} in steps(run)
    assert Repo.get(Work.Run, run.id).state == "waits"
  end

  test "K48-AC6 a step that fails gets its tries, and then Koba asks", %{root: root} do
    run = middle!(root)
    touch!(root, "break")
    launch!(run)
    wait_for(run.id, &(&1.state == "waits"))
    assert Enum.count(steps(run), &(&1 == {7, "claude", "failed"})) == 2
    assert [%{reason: "koba:limit"}] = Questions.open(run)
    before = length(Attempts.list(run))
    off!()
    on!()
    _ = :sys.get_state(Server)
    assert length(Attempts.list(run)) == before
  end
end
