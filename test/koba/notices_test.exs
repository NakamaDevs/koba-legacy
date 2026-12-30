defmodule Koba.NoticesTest do
  @moduledoc "The kept notifications. See `docs/specs/k49-notifications-and-discord.md`."
  # Not async: other processes use the same connection.
  use Koba.DataCase, async: false

  import Koba.AgentFixture, only: [wait_until: 1]
  import Koba.ApiFixture, only: [run!: 2, run!: 3, ask!: 1]

  alias Koba.{Computers, Notices, Repo}
  alias Koba.Computers.Connections
  alias Koba.Notices.{Keeper, Notice}
  alias Koba.Tasks.{Alert, Run, Watcher}
  alias Koba.Work.{Attempts, Questions}

  setup do
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    Notices.subscribe()
    :ok
  end

  defp stopped!(number \\ 7) do
    run = run!(number, [mode: "steps", state: "waits"], [{7, "claude", "done", []}])
    ask!(run)
    :ok = Koba.Work.Notice.stopped(run, :question)
    run
  end

  defp all, do: Repo.all(from(n in Notice, order_by: n.id))

  # A process that is the connection of this computer until the function ends.
  defp connected(id, function) do
    test = self()

    pid =
      spawn(fn ->
        :ok = Connections.enter(id)
        send(test, :entered)
        receive do: (:stop -> :ok)
      end)

    assert_receive :entered
    function.()
    monitor = Process.monitor(pid)
    send(pid, :stop)
    assert_receive {:DOWN, ^monitor, :process, _, _}
    _ = :sys.get_state(Connections)
  end

  defp computer! do
    {:ok, code} = Computers.new_code("laptop", DateTime.utc_now())
    code = code.text |> String.replace("-", "") |> Computers.hash()
    {:ok, id} = Computers.add(code, Computers.hash("key"), DateTime.utc_now())
    id
  end

  defp grace!(time) do
    Application.put_env(:koba, :computer_gone, time)
    on_exit(fn -> Application.delete_env(:koba, :computer_gone) end)
  end

  test "K49-AC1 the notification of a stop is in the database one time" do
    run = stopped!()
    # Koba looks at the same stop again after a new start.
    :ok = Koba.Work.Notice.stopped(Repo.reload(run), :question)

    assert [notice] = all()
    assert %{kind: "question", state: "new", count: 1, source: "Agent"} = notice
    assert notice.path == "/tickets/example/repo/7"
    assert notice.text == "Step 7 needs your answer."
    assert Notices.open_count() == 1
  end

  test "K49-AC1 a run that is done, and one that waits for another person" do
    run = run!(7, [mode: "steps", state: "working"], [{7, "program", "waits", []}])
    Koba.Work.Notice.show(run, "Step 7 waits for another person for 1 hour.")
    assert [%{kind: "person", state: "new"}] = all()
    Notices.settle()
    assert Notices.open_count() == 1

    [attempt] = Attempts.list(run)
    Attempts.update(attempt, state: "done")
    Notices.settle()
    assert Notices.open_count() == 0

    :ok = Koba.Work.Notice.stopped(run, :done)
    assert [%{kind: "done", text: "All steps are done."}] = Notices.open(10)
  end

  test "K49-AC2 a computer that disconnects five times gives one notification" do
    grace!(0)
    start_supervised!(Connections)
    id = computer!()

    for count <- 1..5 do
      connected(id, fn -> :ok end)
      wait_until(fn -> match?([%{count: ^count}], all()) end)
      assert [%{kind: "computer", state: "new"} = notice] = all()
      assert notice.path == "/computers/#{id}"
      assert notice.title == "laptop"
      Notices.see([notice.id])
    end

    # After it is done, the next one is new.
    [notice] = all()
    Notices.finish(notice.id)
    connected(id, fn -> :ok end)
    wait_until(fn -> length(all()) == 2 end)
    assert [%{state: "done", count: 5}, %{state: "new", count: 1}] = all()

    Computers.remove(id)
    assert Notices.open_count() == 0
  end

  test "K49-AC2 a computer that comes back gives no notification, and a removed one too" do
    grace!(200)
    start_supervised!(Connections)
    id = computer!()
    connected(id, fn -> :ok end)

    connected(id, fn ->
      refute_receive :notices_changed, 400
    end)

    Computers.remove(id)
    refute_receive :notices_changed, 400
    assert all() == []
  end

  test "K49-AC3 a question with its answer is done, and one of two is not" do
    run = stopped!()
    [first] = Questions.open(run)
    # A second question of the same stop.
    Repo.insert!(%{first | id: nil, position: 2} |> Ecto.put_meta(state: :built))
    Questions.answered([{first, "yes"}])
    Notices.settle()
    assert Notices.open_count() == 1

    Questions.close(Questions.open(run), "terminal", nil)
    Notices.settle()
    assert [%{state: "done", done_at: %DateTime{}}] = all()
  end

  test "K49-AC3 a failed run that goes on is done, and also after a newer run" do
    run = run!(7, mode: "steps", state: "failed", finished_at: ~U[2026-12-26 11:00:00Z])
    :ok = Koba.Work.Notice.stopped(run, :failed)
    Notices.settle()
    assert [%{kind: "failed", text: "Step 7 stopped with an error."}] = Notices.open(10)

    Koba.Work.update(run, state: "starting", finished_at: nil)
    Notices.settle()
    assert Notices.open_count() == 0

    old = run!(8, mode: "steps", state: "failed", finished_at: ~U[2026-12-26 11:00:00Z])
    :ok = Koba.Work.Notice.stopped(old, :failed)
    run!(8, mode: "steps", started_at: ~U[2026-12-26 12:00:00Z])
    Notices.settle()
    assert Notices.open_count() == 0
  end

  test "K49-AC3 the keeper looks after each change and at its start" do
    run = stopped!()
    Questions.close(Questions.open(run), "answer", "yes")
    start_supervised!({Keeper, pause: 0})
    wait_until(fn -> Notices.open_count() == 0 end)

    other = stopped!(8)
    assert Notices.open_count() == 1
    Questions.close(Questions.open(other), "answer", "yes")
    Koba.Work.broadcast()
    wait_until(fn -> Notices.open_count() == 0 end)
  end

  test "K49-AC6 a done one goes away after 90 days, and an open one stays" do
    stopped!(7)
    stopped!(8)
    [first, second] = all()
    old = DateTime.add(DateTime.utc_now(:second), -91, :day)
    Notices.finish(first.id)
    Repo.update_all(from(n in Notice, where: n.id == ^first.id), set: [done_at: old])
    Repo.update_all(from(n in Notice, where: n.id == ^second.id), set: [last_at: old])
    Notices.settle()
    assert [%{id: id, state: "new"}] = all()
    assert id == second.id
  end

  test "#122 a notification without a run has the ID of the workspace" do
    id =
      Koba.Workspaces.Registry.legacy_id(Path.expand(Application.fetch_env!(:koba, :workspace)))

    finding = %{
      repository: "example/repo",
      package: "plug",
      version: "1.0.0",
      advisory: "GHSA-0000",
      severity: "high"
    }

    assert %Notice{source: "People", workspace_id: ^id} = Notices.people("One new item.", "1")
    assert %Notice{source: "Security", workspace_id: ^id} = Notices.security(finding)

    assert %Notice{source: "Task", workspace_id: ^id} =
             Notices.review(%{task_id: "review", id: Ecto.UUID.generate()}, "Review")
  end

  test "K49-AC13 a review that ended, and a warning until it is resolved" do
    now = DateTime.utc_now(:second)
    fields = %Run{trigger: "manual", state: "running", started_at: now}
    review = Repo.insert!(%{fields | task_id: "daily"})
    :ok = Koba.Tasks.close(review.id, "done")
    read = Repo.insert!(%{fields | task_id: "read-tickets"})
    :ok = Koba.Tasks.close(read.id, "done")
    assert [%{kind: "review", title: "daily", path: path}] = all()
    assert path == "/tasks/daily?run=#{review.id}"

    # The watcher makes this warning, because the read takes too long.
    late = DateTime.add(now, -86_400)
    Repo.insert!(%{fields | task_id: "read-tickets", started_at: late})
    start_supervised!(Watcher)
    :sys.replace_state(Watcher, &%{&1 | awake: late, last: DateTime.utc_now()})
    send(Watcher, :look)
    _ = :sys.get_state(Watcher)
    [alert | _] = Repo.all(Alert)
    assert warning = Enum.find(all(), &(&1.kind == "warning"))
    assert warning.path == "/tasks/read-tickets"
    assert warning.text == alert.text

    for alert <- Repo.all(Alert), do: Koba.Tasks.Watch.dismiss(alert.id)
    Notices.settle()
    assert Repo.reload(warning).state == "done"
  end

  test "K49-AC16 the notification of macOS has the address of its place" do
    test = self()
    before = Application.get_env(:koba, :notify)
    Application.put_env(:koba, :notify, &send(test, {:told, &1, &2, &3}))
    on_exit(fn -> Application.put_env(:koba, :notify, before) end)
    stopped!()
    [%{id: id}] = all()
    path = "/notifications/#{id}"
    assert_receive {:told, "Koba: example/repo 7", "Step 7 needs your answer.", ^path}

    # One word for each part, so no text can become an option.
    assert ["terminal-notifier" | words] = Watcher.click("Title", "Text", path)
    assert ["-title", "Title", "-message", "Text", "-open", address] = Enum.take(words, -6)
    assert address =~ ~r{\Ahttp://localhost:\d+/notifications/#{id}\z}
  end

  test "K49-AC2 a slow command and another person are two notifications of one step" do
    run = run!(7, [mode: "steps", state: "working"], [{7, "claude", "working", []}])
    Koba.Work.Notice.show(run, "Step 7: A command is slow.", "slow")
    Koba.Work.Notice.show(run, "Step 7 waits for another person.")

    assert Enum.sort(for n <- all(), do: {n.text, n.count}) ==
             [{"Step 7 waits for another person.", 1}, {"Step 7: A command is slow.", 1}]
  end
end
