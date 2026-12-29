defmodule Koba.WorkflowObservationTest do
  use Koba.DataCase, async: false
  import Koba.AgentFixture
  alias Koba.Workflow
  alias Koba.Work.{Attempts, Server}
  alias Koba.GitFixture

  setup do
    root = agents!()
    start_supervised!(Koba.Jido)

    instructions!(root, %{
      ".koba/steps/09.md" => "Program: mise run verify",
      ".koba/steps/10.md" => "Program: refuse",
      "scripts/verify_check.pl" => File.read!("scripts/verify_check.pl"),
      "scripts/test_run.pl" => "exit 0;\n"
    })

    clone = Path.join(root, "workspace/repo")
    GitFixture.git!(clone, ~w(merge --ff-only origin/main))

    commands = %{
      "mise" => """
      echo x >> '#{root}/verify.log'
      for check in check:stories security:secrets verify:static verify:assets verify:test; do
        perl scripts/verify_check.pl "$check" || exit $?
      done
      """,
      "mix" => """
      if test "$1" = format && test ! -e '#{root}/once'; then
        touch '#{root}/once'
        exit 75
      fi
      """,
      "gitleaks" => "exit 0",
      "elixir" => "exit 0",
      "refuse" => "exit 13"
    }

    for {name, text} <- commands do
      executable = Path.join(root, "bin/" <> name)
      File.write!(executable, "#!/bin/sh\n" <> text <> "\n")
      File.chmod!(executable, 0o755)
    end

    run =
      Koba.ApiFixture.run!(7, mode: "steps", step: 9, clone: clone, folder: ".", branch: "main")

    %{run: run, root: root}
  end

  test "a restart restores only the saved result and never starts the checks again",
       %{run: run, root: root} do
    stop_supervised!(Koba.Jido)
    assert :ok = Server.launch(run, 9)
    wait_for(run.id, &(&1.state == "waits" or &1.finished_at != nil))
    assert [%{step: 9, state: "done"} = check | _] = Attempts.list(run)
    start_supervised!(Koba.Jido)
    assert {:error, :not_found} = Workflow.observed(run.repository, run.number)
    start_supervised!(Workflow.Continuation)
    _ = :sys.get_state(Workflow.Continuation)

    assert {:ok, %{"attempt" => id, "status" => "passed"}} =
             Workflow.observed(run.repository, run.number)

    assert id == check.id
    assert read(root, "verify.log") == "x\n"

    # The run has a new source. The earlier receipt is still in the audit log.
    {:ok, _} =
      Attempts.start(run, Attempts.list(run), 8, "program",
        state: "done",
        finished_at: DateTime.utc_now(:second),
        proof: %{"commit" => String.duplicate("a", 40)}
      )

    assert {:error, :stale_revision} = Workflow.observed(run.repository, run.number)
  end

  test "the runner ignores a damaged receipt and a duplicated check", %{run: run} do
    assert :ok = Server.launch(run, 9)
    wait_for(run.id, &(&1.state == "waits" or &1.finished_at != nil))
    [attempt | _] = Attempts.list(run)
    assert {:ok, _} = Workflow.observed(run.repository, run.number)

    [program] = attempt.proof["programs"]
    checks = program["checks"]

    for damaged <- [
          %{attempt.proof | "clean" => false},
          %{attempt.proof | "program_launch" => %{"source" => "wrong"}},
          %{attempt.proof | "programs" => [%{program | "checks" => [hd(checks) | checks]}]},
          %{attempt.proof | "programs" => [%{program | "checks" => tl(checks)}]}
        ] do
      Attempts.update(Repo.get!(Koba.Work.Attempt, attempt.id), proof: damaged)
      assert {:error, :invalid_receipt} = Workflow.observed(run.repository, run.number)
    end
  end

  test "#155 the check of a ticket, `mise run verify:related`, has its own graph", %{
    run: run,
    root: root
  } do
    instructions!(root, %{
      ".koba/steps/09.md" => "Program: mise run verify:related",
      ".koba/related.md" => "Skip: **/*.md\n",
      "scripts/related.pl" => File.read!("scripts/related.pl")
    })

    GitFixture.git!(Path.join(root, "workspace/repo"), ~w(merge --ff-only origin/main))
    mise = Path.join(root, "bin/mise")

    File.write!(mise, """
    #!/bin/sh
    echo "$2" >> '#{root}/verify.log'
    [ "$2" = verify:related ] || exit 9
    exec perl scripts/related.pl
    """)

    assert :ok = Server.launch(run, 9)
    wait_for(run.id, &(&1.state == "waits" or &1.finished_at != nil))
    assert [%{step: 9, state: "done"} = check | _] = Attempts.list(run)
    assert [%{"program" => "mise run verify:related"}] = check.proof["programs"]
    assert {:ok, result} = Workflow.observed(run.repository, run.number)
    assert result["status"] == "passed"

    # No file changed after the base, so the rule asks for no test. The assets and all tests did not run,
    # and the graph does not say that they are blocked.
    assert Enum.map(result["steps"], &{&1["id"], &1["attempt"], &1["status"]}) == [
             {"check:stories", 1, "passed"},
             {"security:secrets", 1, "passed"},
             {"verify:static", 2, "passed"},
             {"verify:related", 1, "passed"},
             {"join", 1, "passed"}
           ]

    assert List.last(result["steps"])["needs"] ==
             ~w(check:stories security:secrets verify:static verify:related)

    assert read(root, "verify.log") == "verify:related\n"

    # A row of a check that the complete graph does not have is not valid there.
    wrong = put_in(check.proof, ["programs", Access.at(0), "program"], "mise run verify")
    Attempts.update(Repo.get!(Koba.Work.Attempt, check.id), proof: wrong)
    assert {:error, :invalid_receipt} = Workflow.observed(run.repository, run.number)
  end

  test "K65-AC13 the runner records one local graph for the exact attempt without repeating verify",
       %{run: run, root: root} do
    assert {:error, :not_found} = Workflow.observed(run.repository, run.number)
    assert :ok = Server.launch(run, 9)
    wait_for(run.id, &(&1.state == "waits" or &1.finished_at != nil))
    assert [%{step: 9, state: "done"} = check | _] = Attempts.list(run)
    assert {:ok, result} = Workflow.observed(run.repository, run.number)
    assert result["status"] == "passed"
    assert result["profile"] == "runner"
    assert result["run"] == run.id
    assert result["attempt"] == check.id
    assert result["tree"][run.repository] == check.proof["commit"]

    assert Enum.map(result["steps"], &{&1["id"], &1["attempt"]}) == [
             {"check:stories", 1},
             {"security:secrets", 1},
             {"verify:static", 2},
             {"verify:assets", 1},
             {"verify:test", 1},
             {"join", 1}
           ]

    assert Enum.all?(result["steps"], &(&1["reason"] == "The check passed."))
    assert Enum.all?(result["steps"], &(Map.fetch!(&1, "wake_at") == nil))
    assert {:ok, ^result} = Workflow.observed(run.repository, run.number)
    assert {:error, :not_found} = Workflow.observed(run.repository, "8")
    assert read(root, "verify.log") == "x\n"
    assert {:ok, _} = Workflow.record_checks(run, check)
    assert {:ok, ^result} = Workflow.observed(run.repository, run.number)
    assert read(root, "verify.log") == "x\n"
    Attempts.update(check, old: true)
    assert {:error, :not_found} = Workflow.observed(run.repository, run.number)
  end
end
