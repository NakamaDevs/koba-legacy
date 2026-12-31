defmodule Koba.QueueTest do
  @moduledoc "The queue of tickets. See `docs/specs/k54-queue-of-tickets.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture

  alias Koba.{Board, Observer, Repo, Work}
  alias Koba.Tickets.Issue
  alias Koba.Work.{Attempts, Queue, QueueLine, QueueServer, Questions, Run, Server}

  @moduletag timeout: 180_000

  setup do
    measure = Application.get_env(:koba, :work_measure)
    on_exit(fn -> Application.put_env(:koba, :work_measure, measure) end)
    Application.put_env(:koba, :work_measure, %{cores: 4, load: 0.0, processor: 0})

    # With durable steps, `agents!/0` starts it.
    if not Application.get_env(:koba, :durable_steps), do: start_supervised!(Koba.Jido)
    root = agents!()

    # The clone is for all repositories.
    names = for name <- ~w(repo one two three four), do: "example/#{name}"

    config = %{
      "schema_version" => 1,
      "repositories" => Enum.map(names, &%{"repository" => &1, "path" => "repo"})
    }

    file = Path.join(root, "koba.json")
    File.write!(file, Jason.encode!(config))
    :ok = Koba.Workspace.read_config(file)

    for name <- names do
      issues = for number <- 1..5, do: issue(Path.basename(name), number)
      :ok = Observer.observe(name, fn _ -> {:ok, %{issues: issues, tags: []}} end)
    end

    # Step 1 says that it works, and then it waits here, so a test decides when it ends.
    File.write!(Path.join(root, "hold"), "")

    instructions!(root, %{
      ".koba/steps/01.md" =>
        "Program: touch \"#{root}/works.$(basename \"$PWD\")\"; while [ -e \"#{root}/hold\" ]; do sleep 0.05; done"
    })

    # Two places, so that a test can see a ticket that waits.
    Work.save_setting(heavy_steps: 2)
    Process.put(:root, root)
    %{root: root}
  end

  # The name is in the title, so each worktree has its own folder.
  defp issue(name, number) do
    %Issue{
      number: number,
      title: "#{name} #{number}",
      url: "https://example.test/issues/#{number}",
      created_at: ~U[2026-12-14 08:00:00Z],
      board_status: "Todo",
      comments: []
    }
  end

  defp add!(name, number, form \\ %{}) do
    {:ok, ticket} = Board.ticket("example/#{name}", number)
    {:ok, line} = Queue.add(ticket, form)
    line
  end

  defp waits, do: Enum.map(Queue.view().waits, &name(&1.line))
  defp name(line), do: String.replace_prefix("#{line.repository}##{line.number}", "example/", "")
  defp started, do: Enum.map(Queue.look(), &name/1)
  defp text(line), do: Enum.find(Queue.view().waits, &(&1.line.id == line.id)).text
  defp line(line), do: Repo.get(QueueLine, line.id)

  # The step works then, so a stop does not come in the middle of a query. All processes of a test have one
  # connection, and the end of a process that uses it would close it.
  defp run_of(line) do
    run = Work.get(line(line).run_id)
    settled!(run)
    run
  end

  defp settled!(run) do
    file = Path.join(Process.get(:root), "works." <> Path.basename(run.folder))
    wait_until(fn -> File.exists?(file) end)
  end

  # A run at the end of all its steps, without the work of them. `open` has the criteria without a proof.
  defp done!(line, open \\ []) do
    run = run_of(line)
    :ok = Work.stop(run)

    run.id
    |> Work.get()
    |> Work.update(state: "waits", step: 20, left_open: open, finished_at: nil)
  end

  defp fail!(line) do
    run = run_of(line)
    :ok = Work.stop(run)
    Work.update(Work.get(run.id), state: "failed", finished_at: now())
  end

  defp now, do: DateTime.utc_now(:second)

  # A run with these steps, that no process works on.
  defp run!(number, steps, files, changes \\ []) do
    run = %Run{
      id: Ecto.UUID.generate(),
      repository: "example/repo",
      number: to_string(number),
      title: "Ticket #{number}",
      place: "headless",
      mode: "steps",
      engine: Koba.Flow.Engine.new(),
      clone: Path.join(Application.get_env(:koba, :workspace), "repo"),
      folder: ".worktrees/GH-#{number}",
      branch: "feat/GH-#{number}",
      state: "working",
      started_at: now(),
      changed_at: now()
    }

    # A step goes on only in the worktree of its first step (K55).
    worktree!(run)

    run = Repo.insert!(struct!(run, changes))

    for step <- steps, reduce: [] do
      attempts ->
        handoff = %{"result" => "done", "summary" => "Good.", "decisions" => [], "files" => files}
        fields = [state: "done", handoff: handoff, finished_at: now()]
        {:ok, attempt} = Attempts.start(run, attempts, step, "claude", fields)
        attempts ++ [attempt]
    end

    run
  end

  defp line!(run) do
    Repo.insert!(%QueueLine{
      repository: run.repository,
      number: run.number,
      title: run.title,
      position: 1,
      run_id: run.id,
      added_at: DateTime.utc_now()
    })
  end

  test "K54-AC5 the free places of the computer decide, also for one repository" do
    week = add!("one", 1, %{"due" => "week"})
    add!("two", 1, %{"due" => "later"})
    a = add!("repo", 1)
    b = add!("repo", 2)
    add!("three", 1)
    assert waits() == ["repo#1", "repo#2", "three#1", "one#1", "two#1"]
    assert started() == []
    assert text(a) == "Waits until you start the queue"

    Queue.start()

    # The limit of this test is 2. Both tickets are of one repository, and each has its own worktree.
    assert started() == ["repo#1", "repo#2"]
    assert started() == []
    assert text(week) == "Waits for a place. This computer can run 2 tickets now."

    done!(a)
    assert started() == ["three#1"]
    assert %{done_at: %DateTime{}, ended_at: %DateTime{}} = line(a)
    done!(b)
    assert started() == ["one#1"]
    # The line for later never starts.
    assert waits() == ["two#1"]
    assert hd(Queue.view().waits).reason == :later
  end

  test "K54-AC5 the owner moves the lines, and each ticket has one line" do
    [a, b, c] = for number <- 1..3, do: add!("repo", number)
    d = add!("repo", 4, %{"due" => "week"})
    :ok = Queue.move(c.id, :up)
    assert waits() == ["repo#1", "repo#3", "repo#2", "repo#4"]
    :ok = Queue.move(a.id, :down)
    assert waits() == ["repo#3", "repo#1", "repo#2", "repo#4"]
    # The first one stays, and the last one of today does not go into the week.
    :ok = Queue.move(c.id, :up)
    :ok = Queue.move(b.id, :down)
    assert waits() == ["repo#3", "repo#1", "repo#2", "repo#4"]
    :ok = Queue.move(d.id, :next)
    assert waits() == ["repo#4", "repo#3", "repo#1", "repo#2"]
    :ok = Queue.due(c.id, "later")
    assert waits() == ["repo#4", "repo#1", "repo#2", "repo#3"]
    :ok = Queue.remove(a.id)
    assert waits() == ["repo#4", "repo#2", "repo#3"]
    # A line is a ticket or a release (#158), so the text says "work".
    assert {:error, "This work does not wait" <> _} = Queue.remove(a.id)

    {:ok, ticket} = Board.ticket("example/repo", 2)
    assert {:error, "This ticket is already in the queue"} = Queue.add(ticket, %{})
  end

  test "K54-AC1 a question gives the place to the next ticket" do
    [a, b, c] = for name <- ~w(one two three), do: add!(name, 1)
    Queue.start()
    assert started() == ["one#1", "two#1"]

    # The second ticket waits for a person.
    second = run_of(b)
    :ok = Work.stop(second)
    second = second.id |> Work.get() |> Work.update(state: "waits", step: 3, finished_at: nil)
    attempt = List.last(Attempts.list(second))
    :ok = koba_asks!(second, attempt)
    assert Work.phase(second, Questions.open(second)) == :decision

    assert started() == ["three#1"]
    done!(a)
    done!(c)
    assert started() == []
    assert line(a).done_at && line(c).done_at
    assert line(b).ended_at == nil
    assert [%{phase: :decision}] = Queue.view().works
  end

  defp koba_asks!(run, attempt) do
    Questions.ask_koba(run, attempt, "limit", 3, %{
      "question" => "What does Koba do now?",
      "answers" => [%{"name" => "Go on", "result" => "Again", "can_undo" => true}],
      "recommended" => %{"answer" => "Go on", "reason" => "It is safe."}
    })

    :ok
  end

  test "K54-AC2 a new start of Koba keeps the order, and starts nothing two times" do
    [a, b, c] = for name <- ~w(one two three), do: add!(name, 1)
    d = add!("four", 1)
    Queue.start()
    start_supervised!(QueueServer)
    wait_until(fn -> Enum.count(Work.active()) == 2 end)
    ids = [run_of(a).id, run_of(b).id]

    stop_supervised!(QueueServer)
    stop_supervised!(Server)
    # Koba ended after it saved the identifier, and before the run was there.
    c |> line() |> Ecto.Changeset.change(run_id: Ecto.UUID.generate()) |> Repo.update!()
    start_supervised!({Server, tick: nil})
    start_supervised!(QueueServer)
    wait_until(fn -> line(c).run_id == nil end)
    assert Enum.sort(ids) == Work.active() |> Map.values() |> Enum.map(& &1.id) |> Enum.sort()
    assert waits() == ["three#1", "four#1"]

    done!(a)
    wait_until(fn -> line(c).run_id && Work.get(line(c).run_id) end)
    run_of(c)
    assert line(d).run_id == nil
    assert Repo.aggregate(Run, :count) == 3
  end

  test "K54-AC3 a shared code file holds the second ticket, and a list of entries does not" do
    clone = Path.join(Application.get_env(:koba, :workspace), "repo")

    File.write!(
      Path.join(clone, ".gitattributes"),
      "CHANGELOG.md merge=union\nmix.exs -koba-hold\n"
    )

    first = run!(1, [1, 2, 3, 5, 6], ["CHANGELOG.md", "mix.exs", "lib/a.ex", "lib/b.ex"])
    lists = run!(2, [1, 2, 3, 5], ["CHANGELOG.md", "mix.exs", "lib/c.ex"])
    code = run!(3, [1, 2, 3, 5], ["CHANGELOG.md", "lib/b.ex"])
    for run <- [lists, code], do: line!(run)
    Queue.start()

    assert Queue.hold(lists, 6, Attempts.list(lists), "program") == nil
    assert {:files, %{id: id}, "lib/b.ex"} = Queue.hold(code, 6, Attempts.list(code), "program")
    assert id == first.id

    # The page Queue & runs shows the message of the run, and it names the file.
    Work.update(code, held: "files", queued_at: DateTime.utc_now(), step: 6)
    assert Queue.ready() == []
    assert Work.get(code.id).message =~ "both tickets change the code file lib/b.ex"
    assert Enum.find(Queue.view().works, &(&1.run.id == code.id)).run.message =~ "lib/b.ex"

    # The first ticket is done, so the second one goes on.
    Work.update(Work.get(first.id), state: "waits", step: 20, left_open: [])
    assert Queue.ready() == [code.id]
  end

  test "K54-AC4 the limit of the cost stops new tickets" do
    old = run!(5, [1], [])
    [attempt] = Attempts.list(old)
    Attempts.update(attempt, cost: 4.5)
    Work.update(old, state: "stopped", finished_at: now())
    a = add!("one", 1)
    Work.save_setting(day_cost: 4.5)
    Queue.start()
    assert Queue.cost() == 4.5
    assert started() == []
    assert text(a) == "Waits, because the cost of today at API prices is at its limit of $4.50"
    Work.save_setting(day_cost: 5.0)
    assert started() == ["one#1"]
    # The settings of the page stay.
    assert %{queue: "on", heavy_steps: 2} = Work.setting()
  end

  test "K54-AC4 the cost of yesterday does not count" do
    old = run!(5, [1], [])
    [attempt] = Attempts.list(old)
    Attempts.update(attempt, cost: 4.5, started_at: DateTime.add(now(), -25, :hour))
    assert Queue.cost() == 0.0
  end

  test "K54-AC6 a pause lets the open step end, and the next one waits", %{root: root} do
    a = add!("one", 1)
    Queue.start()
    [run] = Queue.look()
    settled!(run)
    {:ok, ticket} = Board.ticket("example/two", 1)
    {:ok, by_hand} = Work.start_steps(ticket, %{})
    settled!(by_hand)

    Queue.pause()
    assert [%{state: state}] = Attempts.list(run)
    assert state in ~w(starting working)
    File.rm!(Path.join(root, "hold"))

    held = wait_for(run.id, &(&1.held == "paused"))
    assert [%{step: 1, state: "done"}] = Attempts.list(run)
    # The text says that the step is in the queue (#114).
    assert held.message ==
             "Step 2 is in the queue, and the queue is paused. It starts when you continue the queue."

    assert Work.wait(held) == :paused
    look_for(by_hand.id, fn run -> length(Attempts.list(run)) > 1 end)
    # A new start of Koba, or a look, does not end the pause.
    stop_supervised!(Server)
    start_supervised!({Server, tick: nil})
    :ok = Server.places()
    _ = :sys.get_state(Server)
    assert [_] = Attempts.list(run)

    File.write!(Path.join(root, "hold"), "")
    Queue.start()
    wait_until(fn -> length(Attempts.list(run)) == 2 end)
    assert %{held: nil, queued_at: nil} = Work.get(run.id)
    assert line(a).ended_at == nil
  end

  test "K54-AC6 a save of another setting cannot undo a pause" do
    test = self()
    event = Koba.Repo.config()[:telemetry_prefix] || [:koba, :repo]
    query = fn _, _, %{query: query}, _ -> send(test, {:query, query}) end
    :telemetry.attach("settings", event ++ [:query], query, nil)
    on_exit(fn -> :telemetry.detach("settings") end)

    # A page can read the settings before the pause and save them after it, so it writes only its own fields.
    Queue.pause()
    Work.save_setting(heavy_steps: 3)
    queries = queries()
    assert [update] = for(q <- queries, q =~ "heavy_steps\" = ", do: q)
    refute update =~ "\"queue\" = "
    assert %{queue: "off", heavy_steps: 3} = Work.setting()
  end

  defp queries do
    receive do
      {:query, query} -> [query | queries()]
    after
      0 -> []
    end
  end

  test "Three failures isolate one repository and leave other work eligible" do
    lines = for number <- 1..4, do: add!("one", number)
    # One place, so the failures come one after the other.
    Work.save_setting(heavy_steps: 1)
    Queue.start()

    for {line, number} <- Enum.with_index(Enum.take(lines, 3), 1) do
      assert started() == ["one##{number}"]
      fail!(line)
    end

    Work.save_setting(heavy_steps: 2)
    add!("two", 1)
    assert started() == ["two#1"]
    assert %{state: "on"} = Queue.view()
    assert text(List.last(lines)) =~ "3 failures"
    assert started() == []
    Queue.start()
    assert started() == ["one#4"]
  end

  test "K54-AC8 a ticket waits for another one, and a circle is refused" do
    a = add!("one", 1, %{"after" => "#2"})
    b = add!("one", 2, %{"after" => "3"})
    {:ok, ticket} = Board.ticket("example/one", 3)
    assert {:error, "Ticket 1 already waits" <> _} = Queue.add(ticket, %{"after" => "1"})
    assert {:error, "A ticket cannot wait for itself"} = Queue.add(ticket, %{"after" => "3"})
    assert {:error, "Write the number" <> _} = Queue.add(ticket, %{"after" => "2; 3"})
    c = add!("one", 3, %{"due" => "week"})

    Queue.start()
    assert started() == ["one#3"]
    assert text(a) == "Waits until #2 is done"
    fail!(c)
    assert started() == []
    assert text(b) == "Waits until #3 is done"
  end

  test "K54-AC8 the ticket starts when the other one is done" do
    a = add!("one", 1, %{"after" => "2"})
    b = add!("one", 2)
    Queue.start()
    assert started() == ["one#2"]
    done!(b)
    assert started() == ["one#1"]
    assert line(a).run_id
  end

  test "A usage limit holds only the affected account and leaves programs free" do
    run = run!(5, [], [])
    later = DateTime.add(now(), 600)
    {:ok, attempt} = Attempts.start(run, [], 1, "claude", state: "waits", resume_at: later)
    add!("one", 1)
    waiting = run!(4, [], [], repository: "example/two")
    line!(waiting)
    Queue.start()
    assert Queue.hold(waiting, 2, [], "claude") == {:usage, later}
    assert Queue.hold(waiting, 2, [], "fix") == {:usage, later}
    assert Queue.hold(waiting, 2, [], "program") == nil
    assert Queue.hold(%{waiting | server: "other"}, 2, [], "claude") == nil
    assert started() == ["one#1"]
    Attempts.update(attempt, state: "working", resume_at: nil)
    assert Queue.hold(waiting, 2, [], "claude") == nil
  end

  test "K54-AC5 agents have no fixed number, and the owner can save a smaller one" do
    for name <- ~w(one two three four), do: add!(name, 1)

    # Half of a small computer is busy. An agent mostly waits for its model, so this does not stop it.
    Application.put_env(:koba, :work_measure, %{cores: 4, load: 2.0, processor: 50})
    Work.save_setting(heavy_steps: 3)
    Queue.start()
    assert started() == ["one#1", "two#1", "three#1"]
    assert %{capacity: %{target: 3, running: 3, available: 0}} = Queue.view()
    assert started() == []
    Work.save_setting(heavy_steps: nil)
    assert started() == ["four#1"]
  end

  test "A full local disk holds local work and a stale sample admits only one ticket" do
    a = add!("one", 1)
    add!("two", 1)
    Queue.start()
    Application.put_env(:koba, :work_measure, %{cores: 8, processor: 0, disk: :critical})
    assert started() == []
    assert %{capacity: %{target: 0, cause: :disk}} = Queue.view()
    assert text(a) =~ "disk"
    Application.put_env(:koba, :work_measure, %{cores: 8, processor: 0, stale: true})
    assert started() == ["one#1"]
    assert started() == []
  end

  test "K54-AC5 a started ticket that waits for the computer keeps its place in the queue" do
    run = run!(5, [], [])
    Work.update(run, held: "capacity", queued_at: DateTime.utc_now())
    add!("one", 1)
    add!("two", 1)
    Queue.start()
    assert started() == ["one#1"]
    assert waits() == ["two#1"]

    # A wait for the Claude account can be long, so it frees the place.
    Work.update(Work.get(run.id), held: "quota")
    assert started() == ["two#1"]
  end

  test "An account wait frees a slot, also for its repository" do
    run = run!(5, [], [])

    {:ok, _} =
      Attempts.start(run, [], 2, "claude", state: "waits", resume_at: DateTime.add(now(), 600))

    add!("repo", 1)
    add!("one", 1)
    add!("two", 1)
    Queue.start()
    assert started() == ["repo#1", "one#1"]
    assert waits() == ["two#1"]
  end

  test "An unexpected runner exit recovers once under supervision" do
    run = run!(1, [], [])
    pid = self()

    :sys.replace_state(Server, fn state ->
      %{state | runners: Map.put(state.runners, pid, {run.id, 1, now()})}
    end)

    send(Server, {:DOWN, make_ref(), :process, pid, :unexpected_exit})
    _ = :sys.get_state(Server)
    assert Work.get(run.id).finished_at == nil
    settled!(run)
    assert [%{step: 1}] = Attempts.list(run)
    assert Work.get(run.id).finished_at == nil
    assert :ok = Work.stop(run)
  end

  test "K61-AC9 each free place wakes only one held ticket on the same node" do
    Queue.start()
    Application.put_env(:koba, :work_measure, %{cores: 4, processor: 0})
    Work.save_setting(heavy_steps: 1)

    [first, _second, remote, _other] =
      for {number, server} <- [{1, nil}, {2, nil}, {3, "remote"}, {4, "remote"}] do
        run =
          run!(number, [], [],
            server: server,
            held: "capacity",
            step: 2,
            queued_at: DateTime.add(DateTime.utc_now(), number)
          )

        line!(run)
        run
      end

    assert Queue.ready() == [first.id, remote.id]
    assert Queue.ready() == [first.id, remote.id]
    Work.update(first, held: nil, queued_at: nil)
    assert {:ok, _} = Attempts.start(first, [], 2, "program", state: "working")
    assert Queue.ready() == [remote.id]
  end

  test "A queued step rechecks local pressure before starting and after a wait" do
    run = run!(1, [], [])
    line!(run)
    Queue.start()
    Application.put_env(:koba, :work_measure, %{cores: 8, processor: 0, disk: :critical})
    assert Queue.hold(run, 2, [], "program") == {:capacity, :disk}
    assert Queue.hold(%{run | server: "remote"}, 2, [], "program") == nil
    Work.update(run, held: "capacity", queued_at: DateTime.utc_now(), step: 2)
    assert Queue.ready() == []
    Application.put_env(:koba, :work_measure, %{cores: 4, processor: 0})
    assert Queue.ready() == [run.id]
    Queue.pause()
    assert Queue.ready() == []
  end

  test "K54-AC10 a ticket that cannot start has a text, and the next one starts" do
    a = add!("one", 1)
    add!("two", 1)
    Repo.update_all(QueueLine, set: [options: %{"place" => "moon"}])

    Repo.get_by!(QueueLine, repository: "example/two")
    |> Ecto.Changeset.change(options: %{})
    |> Repo.update!()

    Queue.start()
    assert started() == ["two#1"]
    assert %{run_id: nil, problem: "Koba does not know this place"} = line(a)
    assert text(a) == "Koba does not know this place"
    :ok = Queue.again(a.id)
    assert line(a).problem == nil
  end

  test "K54-AC10 a ticket that the owner starts by hand leaves the waiting lines" do
    a = add!("one", 1)
    {:ok, ticket} = Board.ticket("example/one", 1)
    {:ok, run} = Work.start_steps(ticket, %{})
    assert started() == []
    assert %{by_hand: true, run_id: id} = line(a)
    assert id == run.id
    assert Queue.hold(run, 2, []) == nil
    assert {:error, "An agent already works on this ticket"} = Queue.add(ticket, %{})
    settled!(run)
    :ok = Work.stop(run)
    started()
    assert line(a).ended_at
  end

  test "K55-AC22 an open end frees the place, and the ticket after it waits for the real end" do
    a = add!("one", 1)
    b = add!("one", 2, %{"after" => "1"})
    c = add!("one", 3)
    # One place, because the tickets of one repository work together when there are more (#154).
    Work.save_setting(heavy_steps: 1)
    Queue.start()
    assert started() == ["one#1"]
    open = [%{"id" => "T2", "text" => "SECRET words", "reason" => "No test"}]
    run = done!(a, open)

    # Ticket 3 gets the place, and ticket 2 does not start.
    assert started() == ["one#3"]
    assert %{done_at: nil, failed_at: nil, ended_at: %DateTime{}} = ended = line(a)
    assert Queue.end_text(ended) == "All steps ended. The ticket was still open"
    assert text(b) == "Waits until #1 is done. All its steps ended, and the ticket is still open"
    done!(c)
    assert started() == []

    :ok = Koba.Work.Notice.stopped(run, :open)
    assert [notice] = Enum.filter(Koba.Notices.open(10), &(&1.number == "1"))
    assert notice.kind == "open"
    assert notice.text == "All steps ended. The ticket is still open. 1 criterion is open."

    # The next read has only the open tickets.
    issues = for number <- 2..5, do: issue("one", number)
    :ok = Observer.observe("example/one", fn _ -> {:ok, %{issues: issues, tags: []}} end)
    Koba.ApiFixture.close!("example/one", 1)
    assert started() == ["one#2"]
  end

  test "K55-AC22 an open end holds no integration, and it ends a line of failures" do
    first = run!(1, [1, 2, 3, 5, 6, 12], ["lib/a.ex"], step: 12)
    second = run!(2, [1, 2, 3, 5], ["lib/b.ex"])
    line!(second)
    Queue.start()

    # The tickets have no file in common. Only one ticket of a repository integrates at a time (#154).
    assert Queue.hold(second, 6, Attempts.list(second), "program") == nil
    assert {:integration, text} = Queue.hold(second, 12, Attempts.list(second), "program")
    assert text =~ "integrates now"
    Work.update(first, state: "waits", step: 20, left_open: [%{"text" => "It works"}])
    assert Queue.hold(second, 12, Attempts.list(second), "program") == nil

    [a, b, c, d] = for name <- ~w(one two three four), do: add!(name, 1)
    Work.update(second, state: "stopped", finished_at: now())
    started()
    fail!(a)
    started()
    done!(b, [%{"text" => "It works"}])
    started()
    fail!(c)
    fail!(d)
    started()
    assert %{state: "on"} = Queue.view()
  end
end
