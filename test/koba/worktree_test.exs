defmodule Koba.WorktreeTest do
  @moduledoc "A run whose worktree is gone. See `docs/specs/k90-one-true-state.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture
  import Koba.ApiFixture, only: [issue: 1, observe!: 1, run!: 3]

  alias Koba.{GitFixture, Work}
  alias Koba.Work.{Attempts, Questions, Worktree}

  setup do
    if not Application.get_env(:koba, :durable_steps), do: start_supervised!(Koba.Jido)
    root = agents!()
    observe!([issue(7)])
    %{root: root, clone: Path.join(root, "workspace/repo")}
  end

  defp run(clone, fields \\ [], tries \\ [{2, "claude", "done", good()}]),
    do: run!(7, Keyword.merge([mode: "steps", state: "waits", clone: clone], fields), tries)

  defp good, do: [handoff: %{"result" => "done", "summary" => "Good."}]

  # Another computer, whose files are in the folder `mini`. The false program can copy one file from it. Nobody
  # saved a real error of this command, so these two texts are invented, and Koba does not read them.
  defp mini!(root) do
    File.mkdir_p!(Path.join(root, "mini"))

    File.write!(Path.join(root, "bin/rex"), """
    #!/bin/sh
    printf '%s\\n' "$*" >> "#{root}/rex.log"
    shift 2
    [ -e "#{root}/sleeps" ] && { echo "Error: the server does not answer"; exit 1; }
    [ "$1" = cp ] && cp "#{root}/mini/${2#:}" "$3" 2> /dev/null || { echo "Error: no such file"; exit 1; }
    """)

    fn path ->
      file = Path.join([root, "mini", path])
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, "x")
    end
  end

  test "K55-AC7 only a clone without the folder is a clear answer", %{clone: clone} do
    run = run(clone)
    assert Worktree.look(run).worktree == "gone"
    assert Work.get(run.id).worktree == "gone"
    # A look is no change of the work.
    assert Work.get(run.id).changed_at == run.changed_at
    assert Worktree.refusal(run) =~ "Start again"

    worktree!(run)
    assert Worktree.look(run).worktree == "here"
    assert Worktree.refusal(run) == nil

    # The disk is not connected.
    assert Worktree.look(%{run | clone: clone <> "-no-disk"}).worktree == "unknown"
  end

  test "K55-AC7 before the first good step, a missing folder is no loss", %{clone: clone} do
    run = run(clone, [], [{2, "claude", "failed", []}])
    assert Worktree.look(run).worktree in [nil, "unknown"]
  end

  test "K55-AC7 another computer that does not answer is not \"gone\"", %{root: root} do
    put = mini!(root)
    run = run("~/work/repo", place: "rex", server: "mini")
    File.write!(Path.join(root, "sleeps"), "")
    assert Worktree.look(run).worktree == "unknown"
    assert Worktree.refusal(run) == nil

    File.rm!(Path.join(root, "sleeps"))
    # Koba sees neither the clone nor the worktree.
    assert Worktree.look(run).worktree == "unknown"
    put.("work/repo/.git/HEAD")
    assert Worktree.look(run).worktree == "gone"
    put.("work/repo/#{run.folder}/.git")
    assert Worktree.look(run).worktree == "here"

    # A look only copies files, so it opens nothing.
    commands = root |> read("rex.log") |> String.split("\n", trim: true)
    assert Enum.all?(commands, &(&1 =~ ~r/^-S mini cp :/))
  end

  test "K55-AC7 no message, step, or answer goes to a run without its worktree", context do
    run = run(context.clone, place: "rex", session: "session:1")
    [attempt] = Attempts.list(run)
    more = %{"reason" => "product_choice", "needed_step" => 3}
    Questions.ask(run, attempt, [Map.merge(question(), more)])
    [open] = Questions.open(run)
    assert {:error, "The worktree " <> _} = Work.say(run, "", "Go on")
    assert {:error, "The worktree " <> _} = Work.say(run, "7", "")
    assert {:error, "The worktree " <> _} = Work.answer(open.id, "CSV")
    assert {:error, "no_worktree", _} = Koba.Api.Act.answer("#{open.id}", "CSV")
    assert [_] = Attempts.list(run)
    refute File.exists?(Path.join(context.root, "rex.log"))
    # The owner can still stop it.
    assert :ok = Work.stop(run)
  end

  # The same lines as in `start.sh`.
  defp script(root, run, how) do
    home = Path.join(root, "home")
    folder = Path.join([home, ".koba/runs", run.id, "attempt"])
    File.mkdir_p!(folder)

    program = Path.join(root, "start-#{how}")

    File.write!(program, """
    #!/bin/sh
    set -eu
    id=$1 run=$2 clone=$3 folder=$4 branch=$5 how=$6 default=
    fail() { echo "$1"; exit 1; }
    . "$7"
    """)

    File.chmod!(program, 0o755)
    file = Path.expand("priv/work/worktree.sh")
    values = [run.id, folder, run.clone, run.folder, run.branch, how, file]
    Koba.Command.run([program | values], env: [{"HOME", home}], cd: root)
  end

  test "K55-AC7 only the first start of a run makes a worktree", %{root: root, clone: clone} do
    run = run(clone, [], [])
    folder = Path.join(clone, run.folder)
    assert {_, 0} = script(root, run, "start")
    assert File.dir?(folder)
    File.rm_rf!(folder)

    for how <- ["start", "resume"] do
      assert {text, 1} = script(root, run, how)
      assert text =~ "The worktree #{run.folder} is gone"
      refute File.dir?(folder)
    end

    # A new run gets a new one in the same place, although Git still knows the old one.
    new = %{run | id: Ecto.UUID.generate()}
    assert {_, 0} = script(root, new, "start")
    assert File.dir?(folder)
    assert GitFixture.git!(clone, ["worktree", "list"]) =~ run.branch
  end
end
