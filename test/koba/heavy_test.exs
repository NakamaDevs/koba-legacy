defmodule Koba.HeavyTest do
  @moduledoc "The places for the heavy steps. See `docs/specs/k46-stay-up-on-a-busy-computer.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture

  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempts, Heavy, Run, Server}

  @moduletag timeout: 120_000

  setup do
    root = agents!()
    measure = Application.get_env(:koba, :work_measure)
    on_exit(fn -> Application.put_env(:koba, :work_measure, measure) end)

    # Step 9 works until the file of its ticket is gone.
    instructions!(root, %{
      ".koba/steps/09.md" =>
        "Program: while [ -e \"#{root}/hold.$(basename \"$PWD\")\" ]; do sleep 0.05; done"
    })

    # Step 10 is not a part of these tests.
    File.write!(Path.join(root, "hold"), "")
    %{root: root}
  end

  # A run that did steps 1 to 8, so step 9 comes next.
  defp start!(root, number, changes \\ []) do
    now = DateTime.utc_now(:second)
    File.write!(hold(root, number), "")

    run = %Run{
      id: Ecto.UUID.generate(),
      repository: "example/repo",
      number: to_string(number),
      title: "Search",
      place: "headless",
      mode: "steps",
      clone: Path.join(root, "workspace/repo"),
      folder: ".worktrees/GH-#{number}",
      branch: "feat/GH-#{number}",
      started_at: now,
      changed_at: now
    }

    run = Repo.insert!(struct!(run, changes))
    if run.server == nil, do: worktree!(run)
    done = %{"result" => "done", "summary" => "Good.", "decisions" => []}
    fields = [state: "done", handoff: done, finished_at: now]
    {:ok, _} = Attempts.start(run, [], 8, "program", fields)
    :ok = Server.launch(run)
    run
  end

  defp hold(root, number), do: Path.join(root, "hold.GH-#{number}")
  defp works?(run), do: Enum.any?(Attempts.list(run), &(&1.step == 9))
  defp works!(run), do: look_for(run.id, &works?/1)
  defp waits!(run), do: wait_for(run.id, &(&1.queued_at != nil))

  test "K46-AC9 two steps work, and the third one waits for a place", %{root: root} do
    Work.save_setting(heavy_steps: 2)
    [a, b, c] = for number <- [1, 2, 3], do: start!(root, number)
    wait_until(fn -> length(Heavy.working()) == 2 and length(Heavy.waiting()) == 1 end)
    [last] = Heavy.waiting()

    assert last.message =~
             "Step 9 is in the queue. Koba does only a few heavy steps at the same time"

    assert last.message =~ "are first."
    assert Work.queued?(last)
    # A program outside knows no new word.
    assert Work.phase(last, []) == :works

    # More looks give no place.
    for _ <- 1..15, do: look()
    _ = :sys.get_state(Server)
    assert length(Heavy.working()) == 2

    [{first, 9} | _] = Heavy.working()
    File.rm!(hold(root, first.number))
    works!(last)
    refute Work.queued?(Work.get(last.id))
    for run <- [a, b, c], do: assert(Enum.count(Attempts.list(run), &(&1.step == 9)) == 1)
  end

  test "K61-AC4 the next step waits for disk space and starts when it is free", %{root: root} do
    Application.put_env(:koba, :work_measure, %{processor: 10, load: 1.0, disk: :critical})
    run = start!(root, 1)
    assert waits!(run).message =~ "disk space"
    refute works?(run)
    Application.put_env(:koba, :work_measure, %{processor: 10, load: 1.0, disk: :normal})
    works!(run)
    assert Enum.count(Attempts.list(run), &(&1.step == 9)) == 1
  end

  test "K46-AC10 the first one that waits starts first, also after a new start", %{root: root} do
    Work.save_setting(heavy_steps: 1)
    a = start!(root, 1)
    wait_until(fn -> works?(a) end)
    b = start!(root, 2)
    waits!(b)
    c = start!(root, 3)
    waits!(c)
    assert Work.get(c.id).message =~ "is in the queue"

    stop_supervised!(Server)
    start_supervised!({Server, tick: nil})
    assert Enum.map(Heavy.waiting(), & &1.number) == ["2", "3"]

    File.rm!(hold(root, 1))
    works!(b)
    assert Enum.map(Heavy.waiting(), & &1.number) == ["3"]
    refute works?(c)
    File.rm!(hold(root, 2))
    works!(c)
  end

  test "K46-AC11 a busy computer gives no place", %{root: root} do
    Work.save_setting(load_limit: 50)
    Application.put_env(:koba, :work_measure, %{load: 51.0, processor: 95})
    run = start!(root, 1)

    assert waits!(run).message ==
             "Step 9 is in the queue until this computer is less busy. Its load is above 50. It starts by itself."

    for _ <- 1..15, do: look()
    _ = :sys.get_state(Server)
    refute works?(run)

    Application.put_env(:koba, :work_measure, %{load: 20.0, processor: 95})
    works!(run)
  end

  test "K46-AC12 the owner stops a run that waits", %{root: root} do
    Application.put_env(:koba, :work_measure, %{load: 9_999.0, processor: 100})
    run = start!(root, 1)
    waits!(run)
    :ok = Work.stop(Work.get(run.id))
    assert %{state: "stopped", queued_at: nil} = Work.get(run.id)
    assert Heavy.waiting() == []
    Application.put_env(:koba, :work_measure, %{load: 0.0, processor: 0})
    for _ <- 1..15, do: look()
    _ = :sys.get_state(Server)
    refute works?(run)
  end

  test "each computer has its own places, and only this one has a load" do
    here = %Run{id: "a", repository: "example/repo", number: "1"}
    there = %Run{id: "b", repository: "example/repo", number: "2", server: "mini"}
    calm = %{load: 1.0, processor: 1}
    busy = %{load: 500.0, processor: 99}

    assert Heavy.reason(here, calm, [{there, 9}], [there], {1, 50}) == nil
    assert {:places, [{^there, 9}]} = Heavy.reason(there, calm, [{there, 9}], [], {1, 50})
    assert Heavy.reason(here, busy, [], [], {1, 50}) == {:load, 50}
    assert Heavy.reason(there, busy, [], [], {1, 50}) == nil
    # The load alone is not enough, and neither is a missing number.
    assert Heavy.reason(here, %{load: 500.0, processor: 50}, [], [], {1, 50}) == nil
    assert Heavy.reason(here, %{load: nil, processor: nil}, [], [], {1, 50}) == nil
    other = %{here | id: "c"}
    assert Heavy.reason(here, calm, [], [other, here], {1, 50}) == {:turn, 1}
    assert Heavy.text(9, {:turn, 1}) == "Step 9 is in the queue. 1 ticket is before it."
    refute Heavy.heavy?(9, "fix")
    assert is_float(Heavy.load())
  end
end
