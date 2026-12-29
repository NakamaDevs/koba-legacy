defmodule Koba.ReleasesTest do
  @moduledoc "The release tasks in the queue. See `docs/specs/k86-release-in-the-queue.md`."
  use Koba.DataCase, async: false

  import Koba.ReleaseFixture

  alias Koba.{Releases, Repo, Work}
  alias Koba.Releases.Task
  alias Koba.Work.{Attempts, Heavy, Queue, QueueLine, Run}

  @calm %{cores: 4, load: 0.0, processor: 0}

  setup do
    context = koba!()
    :ok = Queue.start()
    context
  end

  defp add!(form \\ %{}) do
    {:ok, line} = Releases.add("example/repo", form)
    line
  end

  defp task(line), do: Repo.get_by!(Task, line_id: line.id)
  defp works, do: Enum.map(Queue.view().works, & &1.line.id)
  defp waits, do: Enum.map(Queue.view().waits, & &1.line.id)
  defp now, do: DateTime.utc_now(:second)

  defp start!(line) do
    assert Queue.look() == []
    assert %{state: "works"} = task(line)
    line
  end

  # Does the next part without its program.
  defp part!(line, status \\ 0, result \\ %{}) do
    assert {:ok, task, part} = Releases.begin(task(line).id, @calm)
    result = Map.merge(%{"text" => "The part #{part}"}, result)
    {:ok, _} = Releases.ended(task.id, part, task.parts[part]["n"], status, result)
    part
  end

  defp version!(line) do
    commands = %{"version" => ["VERSION"], "check" => "true"}

    part!(line, 0, %{
      "base" => "b",
      "commit" => "c",
      "version" => "0.2.0",
      "commands" => commands
    })
  end

  defp run!(steps \\ []) do
    run =
      Repo.insert!(%Run{
        id: Ecto.UUID.generate(),
        repository: "Example/Repo",
        number: "7",
        title: "A ticket",
        place: "headless",
        clone: "/tmp/clone",
        folder: "/tmp/clone/.worktrees/GH-7",
        branch: "feat/GH-7-a-ticket",
        mode: "steps",
        state: "working",
        started_at: now(),
        changed_at: now()
      })

    for {step, fields} <- steps, reduce: [] do
      attempts ->
        {:ok, attempt} = Attempts.start(run, attempts, step, "program", fields)
        attempts ++ [attempt]
    end

    run
  end

  test "K86-AC1 the queue has one release that waits, and it keeps the order of the lines" do
    line = add!()
    assert {:error, text} = Releases.add("Example/Repo")
    assert text =~ "already waits"

    ticket =
      Repo.insert!(%QueueLine{
        repository: "example/repo",
        number: "1",
        title: "A ticket",
        position: 9,
        added_at: DateTime.utc_now()
      })

    assert waits() == [line.id, ticket.id]
    assert :ok = Queue.move(line.id, :down)
    assert waits() == [ticket.id, line.id]
    assert :ok = Queue.due(line.id, "later")
    assert Enum.find(Queue.view().waits, &(&1.line.id == line.id)).text =~ "later"
    # A release has no ticket, so a page of a ticket does not find it.
    assert map_size(Queue.waiting()) == 1
    assert {:error, _} = Queue.remove(line.id)
    assert :ok = Releases.remove(line.id)
    assert waits() == [ticket.id]
    assert %{state: "removed", failed_commit: "" <> _} = task(line)
    assert {:error, _} = Releases.remove(line.id)
  end

  test "K86-AC9 a repository without its commands gets no release", context do
    push!(context, %{".koba/release.md" => "Check: true\n"})
    assert {:error, text} = Releases.add("example/repo")
    assert text =~ "Version:"
    assert Repo.all(QueueLine) == []
  end

  test "K86-AC1 the pause stops a release, and the limit of the cost does not" do
    line = add!()
    Queue.pause()
    Queue.look()
    assert %{state: "waits"} = task(line)
    :ok = Queue.start()
    :ok = Work.save_setting(day_cost: 0.0)
    start!(line)
    assert works() == [line.id]
    # Another release can wait now, and it starts after this one.
    next = add!()
    Queue.look()
    assert %{state: "waits"} = task(next)
    assert [%{text: "Waits for the release of example/repo"}] = Queue.view().waits
    Queue.pause()
    assert :wait = Releases.begin(task(line).id, @calm)
    assert [%{line: line, run: task}] = Queue.view().works
    assert Queue.work_text(line, task) =~ "the queue is paused"
    assert {:error, text} = Releases.remove(line.id)
    assert text =~ "works now"
  end

  test "K86-AC19 a release and step 12 or 16 of a ticket never work at the same time" do
    line = start!(add!())
    run = run!()

    for step <- [12, 16] do
      assert {:release, _} = reason = Queue.hold(run, step, [], "program")
      assert Queue.held(reason) == "release"

      assert Queue.step_text(step, reason) ==
               "Step #{step} is in the queue, because a release of Example/Repo works now."
    end

    # The other steps, and a correction by Claude, only change the branch of the ticket.
    assert nil == Queue.hold(run, 9, [], "program")
    assert nil == Queue.hold(run, 12, [], "fix")

    # The held step goes on after the release on GitHub, and does not wait for the local update.
    run
    |> Ecto.Changeset.change(held: "release", step: 12, queued_at: DateTime.utc_now())
    |> Repo.update!()

    assert Queue.ready() == []
    version!(line)
    for _ <- 1..3, do: part!(line)
    assert Work.get(run.id).message =~ "a release of Example/Repo"
    assert Queue.ready() == [run.id]
  end

  test "K86-AC19 a release waits for an open step 12 of a ticket" do
    run = run!([{12, [state: "working"]}])
    line = add!()
    Queue.look()
    assert [%{text: "Waits for step 12 of Example/Repo #7"}] = Queue.view().waits
    run |> Attempts.list() |> hd() |> Attempts.update(state: "done", finished_at: now())
    start!(line)
  end

  test "K86-AC19 a failed release gives the lock back, and asks for it again" do
    line = start!(add!())
    version!(line)
    assert part!(line, 1, %{"text" => "The check failed"}) == "check"

    assert %{state: "failed", holds: false, failed_commit: "b", message: "The check failed"} =
             task(line)

    assert [%{phase: :failed}] = Queue.view().works
    run = run!([{12, [state: "working"]}])
    assert :ok = Releases.again(line.id)
    assert {:error, _} = Releases.again(line.id)
    assert :wait = Releases.begin(task(line).id, @calm)
    assert task(line).message =~ "Waits for step 12"
    run |> Attempts.list() |> hd() |> Attempts.update(state: "done", finished_at: now())
    # It goes on with the part that failed, in a new folder.
    assert {:ok, %{parts: %{"check" => %{"n" => 2}}}, "check"} =
             Releases.begin(task(line).id, @calm)
  end

  test "a new release replaces the older one that failed" do
    old = start!(add!())
    part!(old, 1)
    line = start!(add!())
    assert %{state: "replaced"} = task(old)
    assert works() == [line.id]
    assert [%{id: id} = ended] = Queue.view().ended
    assert id == old.id
    assert Queue.end_text(ended) =~ "newer release"
  end

  test "three failures of releases stop the queue of the repository" do
    for _ <- 1..3, do: add!() |> start!() |> part!(1)
    line = add!()
    Queue.look()
    assert %{state: "waits"} = task(line)
    assert [%{text: text}] = Queue.view().waits
    assert text =~ "3 failures"
  end

  test "K86-AC19 Check and Build take a place of the computer, and the other parts do not" do
    :ok = Work.save_setting(heavy_steps: 1)
    ticket = run!([{9, [state: "working"]}])
    line = start!(add!())
    version!(line)
    assert :wait = Releases.begin(task(line).id, @calm)

    assert task(line).message =~
             "The part Check is in the queue. Koba does only a few heavy steps"

    assert task(line).message =~ "Example/Repo #7 is first."
    queued = task(line).queued_at
    assert :wait = Releases.begin(task(line).id, @calm)
    assert task(line).queued_at == queued

    # Now the ticket waits behind the release, and then for it.
    ticket |> Attempts.list() |> hd() |> Attempts.update(state: "done", finished_at: now())

    ticket =
      ticket |> Ecto.Changeset.change(step: 14, queued_at: DateTime.utc_now()) |> Repo.update!()

    assert {:turn, 1} = Heavy.refusal(ticket, @calm)
    assert {:ok, _, "check"} = Releases.begin(task(line).id, @calm)
    assert {:places, _} = reason = Heavy.refusal(ticket, @calm)
    assert Heavy.text(14, reason) =~ "The release of example/repo is first."
    assert Heavy.ready() == []
  end
end
