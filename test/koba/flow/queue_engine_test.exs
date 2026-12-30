defmodule Koba.Flow.QueueEngineTest do
  @moduledoc "The queue of tickets holds a durable step. See `docs/specs/k54-queue-of-tickets.md`."
  use ExUnit.Case, async: false

  import Koba.AgentFixture
  import Koba.StepsFixture

  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempts, Queue, QueueLine, Server}

  @moduletag timeout: 300_000

  setup do
    committed!()
    root = durable!()
    run = middle!(root)

    Repo.insert!(%QueueLine{
      repository: run.repository,
      number: run.number,
      title: run.title,
      position: 1,
      run_id: run.id,
      added_at: DateTime.utc_now()
    })

    Queue.start()
    %{root: root, run: run}
  end

  defp held(run, held), do: wait_for(run.id, &(&1.held == held))

  # What starts a step that waits: a change of the queue, a tick, and a new start of Koba.
  defp nothing_starts!(run) do
    before = steps(run)

    for _ <- 1..3 do
      :ok = Server.places()
      look()
    end

    off!()
    on!()
    :ok = Server.places()
    look()

    # Koba ignores a request for a look while it looks. So the next change of the test comes after the last look.
    wait_until(fn ->
      match?(%{probe: nil, runners: r} when r == %{}, :sys.get_state(Server))
    end)

    assert steps(run) == before
    assert Work.get(run.id).held
  end

  defp one_time!(root, run) do
    ended(run)
    assert lines(root, "claude.steps") == ["7", "10"]
    assert lines(root, "mise.log") == ["run checks"]
    numbers = Enum.map(steps(run), &elem(&1, 0))
    assert numbers == Enum.uniq(numbers)
    assert Enum.all?(steps(run), &(elem(&1, 2) == "done"))
  end

  test "K54-AC6 the step ends while Koba is off, and the pause holds the next one",
       %{root: root, run: run} do
    wait = Path.join(root, "wait")
    File.write!(wait, "")

    File.write!(
      Path.join(root, "do.7"),
      File.read!(Path.join(root, "do.7")) <>
        ~s(\ntouch "#{root}/in"; while [ -e "#{wait}" ]; do sleep 0.05; done\n)
    )

    launch!(run)
    wait_until(fn -> File.exists?(Path.join(root, "in")) end)
    Queue.pause()
    off!()
    File.rm!(wait)
    [folder] = processes(run)
    wait_until(fn -> File.exists?(Path.join(folder, "status")) end)
    on!()

    held(run, "paused")
    assert {7, "claude", "done"} = List.last(steps(run))
    nothing_starts!(run)
    Queue.start()
    one_time!(root, run)
    assert %{held: nil, queued_at: nil} = Work.get(run.id)
  end

  # #115: the queue opens while the process that put the step in the queue still works. The server has no tick
  # here, so only the request of the queue can start the step.
  test "#115 a step that can leave the queue starts, also when its process still ends its turn",
       %{root: root, run: run} do
    Queue.pause()
    launch!(run)
    before = held(run, "paused")
    assert before.message =~ "the queue is paused"

    # The process cannot end before the server gets the answer of its look.
    waits = for {pid, {id, _, _}} <- :sys.get_state(Server).runners, id == run.id, do: pid
    stopped = Enum.filter(waits, &(Process.alive?(&1) and :erlang.suspend_process(&1)))
    Queue.start()

    wait_until(fn ->
      match?(%{probe: nil}, :sys.get_state(Server)) and
        elem(Process.info(Process.whereis(Server), :message_queue_len), 1) == 0
    end)

    Enum.each(stopped, &:erlang.resume_process/1)
    one_time!(root, run)

    now = Work.get(run.id)
    assert %{held: nil, queued_at: nil} = now
    refute now.message == before.message
  end

  test "K54-AC6 a pause and its end at the same time lose no step", %{root: root, run: run} do
    launch!(run)

    for _ <- 1..15 do
      Queue.pause()
      Queue.start()
    end

    one_time!(root, run)
  end

  test "K54-AC3 a step that waits for a code file goes on after the other ticket", %{
    root: root,
    run: run
  } do
    now = DateTime.utc_now(:second)

    first =
      Repo.insert!(%Work.Run{
        id: Ecto.UUID.generate(),
        repository: run.repository,
        number: "8",
        title: "First",
        place: "headless",
        mode: "steps",
        engine: "flow",
        clone: run.clone,
        folder: ".worktrees/GH-8-first",
        branch: "feat/GH-8-first",
        state: "waits",
        step: 11,
        turn: 1,
        started_at: now,
        changed_at: now
      })

    attempts =
      for step <- [5, 6], reduce: [] do
        attempts ->
          handoff = %{"result" => "done", "summary" => "Good.", "files" => ["lib/link.ex"]}
          fields = [state: "done", handoff: handoff, finished_at: now]
          {:ok, attempt} = Attempts.start(first, attempts, step, "claude", fields)
          attempts ++ [attempt]
      end

    # The first run waits for the owner before its push, and its change is not on the main branch. A ticket
    # in the steps 12 to 16 holds the integration of the repository (#154), so this one is before them.
    {:ok, owner} = Attempts.start(first, attempts, 11, "owner", state: "waits", turn: first.turn)

    launch!(run)
    assert held(run, "files").message =~ "both tickets change the code file lib/link.ex"
    nothing_starts!(run)
    assert Attempts.open(Attempts.list(first)).id == owner.id
    assert :ok = Work.stop(Work.get(first.id))
    :ok = Server.places()
    one_time!(root, run)
  end
end
