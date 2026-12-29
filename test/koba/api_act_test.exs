defmodule Koba.ApiActTest do
  @moduledoc "What the API does, without its address. See `docs/specs/k31-act-from-outside.md`."
  use Koba.DataCase, async: false

  import ExUnit.CaptureLog
  import Koba.AgentFixture, except: [ask!: 1, ask!: 2]
  import Koba.ApiFixture

  alias Koba.{Board, Observer, Repo, Work}
  alias Koba.Api.Act
  alias Koba.Work.{Attempts, Questions, Run}

  setup do
    start_supervised!(Koba.Jido)
    root = agents!()
    # A program of a step does not end, so nothing changes during the test.
    File.write!(Path.join(root, "hold"), "")
    tracker!([issue(1)])
    start_supervised!(Koba.Observer.One)
    observe!([issue(1), issue(2)])

    # At the end, no program may use the connection of the test.
    on_exit(fn -> File.rm_rf(Path.join(root, "hold")) end)
    %{root: root}
  end

  # Rex takes the first tab and says nothing more, so no process of Koba works in the background.
  defp quiet!(root) do
    File.write!(Path.join(root, "silent"), "")
    Work.save_setting(place: "rex", server: nil, folders: %{})
  end

  defp runs, do: Repo.aggregate(Run, :count)

  defp same(run), do: Map.take(run, [:mode, :place, :server, :step, :prompt, :may_push, :parts])

  test "K31-AC1 the button and the API start the same run", %{root: root} do
    quiet!(root)

    for {fields, form} <- [
          {%{}, Map.drop(Work.form(), [])},
          {%{"kind" => "fix", "place" => "rex", "step" => 7, "message" => "Be quick"},
           %{
             "kind" => "fix",
             "place" => "rex",
             "server" => "",
             "step" => "7",
             "text" => "Be quick"
           }}
        ] do
      {:ok, fields} = Act.check("start", fields)
      {:ok, ticket} = Board.ticket("example/repo", 1)
      {:ok, button} = Work.start_steps(ticket, form)
      # Git can fail when two runs make a worktree in one clone at the same time.
      button = settled(button.id)
      assert {:ok, %{started: true} = answer} = Act.start("example/repo", "2", fields)
      api = settled(answer.run.id)
      assert same(button) == same(api)
      assert Path.dirname(button.branch) == Path.dirname(api.branch)

      attempts = fn run -> for a <- Attempts.list(run), do: {a.step, a.kind} end
      assert attempts.(button) == attempts.(api)
      for run <- [button, api], do: :ok = Work.stop(run)
    end
  end

  test "K31-AC2 K31-AC10 a second start gives the active run, and a stop ends it", %{root: root} do
    quiet!(root)
    {:ok, %{started: true, run: run}} = Act.start("example/repo", "1", %{})
    settled(run.id)

    more = %{"step" => 9, "message" => "Another one"}
    # The letters of the name do not count, as on the page.
    for name <- ["example/repo", "Example/Repo"] do
      assert {:ok, %{started: false, run: %{id: id}}} = Act.start(name, "1", more)
      assert id == run.id
    end

    Work.update(Work.get(run.id), state: "waits")
    assert {:ok, %{started: false, run: %{phase: :message}}} = Act.start("example/repo", "1", %{})
    assert runs() == 1
    refute_received {:tracker, _}

    assert {:ok, %{run: %{state: "stopped"}}} = Act.stop("example/repo", "1")
    assert {:error, "no_run", _} = Act.stop("example/repo", "1")
    assert {:error, "no_run", _} = Act.stop("example/repo", "99")
    assert File.dir?(Path.join([root, "workspace/repo", Work.get(run.id).folder]))
  end

  test "K31-AC2 K31-AC3 two first starts of a new ticket make one read and one run", %{root: root} do
    quiet!(root)
    tracker!([issue(1), issue(2), issue(3)])

    answers =
      for(_ <- 1..2, do: Task.async(fn -> Act.start("example/repo", "3", %{}) end))
      |> Task.await_many(20_000)

    assert [{:ok, first}, {:ok, second}] = answers
    assert first.run.id == second.run.id
    assert Enum.sort([first.started, second.started]) == [false, true]
    assert runs() == 1
    assert_received {:tracker, "example/repo"}
    refute_received {:tracker, _}
    settled(first.run.id)
    assert length(Regex.scan(~r/^new /m, read(root, "rex.log"))) == 1
  end

  test "K31-AC4 a ticket that does not exist, is closed, or cannot be read" do
    assert {:error, "not_found", _} = Act.start("example/repo", "99", %{})
    assert_received {:tracker, "example/repo"}

    # Directly after a read of this ticket, Koba reads nothing, and says when it can.
    assert {:error, "too_early", text} = Act.start("example/repo", "99", %{})
    assert text =~ ~r/in \d+ seconds/

    assert {:error, "not_found", _} = Act.start("example/none", "1", %{})
    # A closed ticket is not in the list any more.
    observe!([issue(1)])
    close!(2)
    assert {:error, "closed", _} = Act.start("example/repo", "2", %{})
    refute_received {:tracker, _}

    observe!("example/other", [issue(1)])
    tracker!(fn _ -> {:error, "SECRET /Users/somebody/file"} end)
    capture_log(fn -> send(self(), Act.start("example/other", "2", %{})) end)
    assert_received {:error, "tracker", text}
    refute text =~ "SECRET"
    assert runs() == 0
  end

  test "K31-AC4 a saved ticket that is not open any more is unknown" do
    observe!([issue(1)])
    assert {:ok, _} = Board.ticket("example/repo", 2)
    assert {:error, "not_found", _} = Act.start("example/repo", "2", %{})
    assert_received {:tracker, "example/repo"}
    assert runs() == 0
  end

  test "K31-AC4 an error of the start gives its text without a path" do
    observe!("example/other", [issue(1)])
    assert {:error, "not_started", text} = Act.start("example/other", "1", %{})
    assert text =~ "no clone"
  end

  test "K31-AC7 a run with a question for the page, also with an earlier number", %{root: root} do
    quiet!(root)

    ended = [mode: "steps", state: "stopped", finished_at: ~U[2026-12-26 11:00:00Z]]
    run = run!(1, ended, [{12, "program", "returned", []}])
    ask!(run, %{"reason" => "koba:control"})
    Questions.close(Questions.open(run), "stop", nil)
    text = %{"message" => "The owner permits mise.toml"}
    assert {:error, "only_page", _} = Act.start("example/repo", "1", text)

    # Linear can give a ticket a new number.
    observe!("example/linear", [issue("NEW-1", aliases: ["OLD-1"])])

    old =
      run!("OLD-1", [repository: "example/linear"] ++ ended, [{12, "program", "returned", []}])

    ask!(old, %{"reason" => "koba:evidence"})

    for number <- ["NEW-1", "OLD-1"],
        do: assert({:error, "only_page", _} = Act.start("example/linear", number, %{}))

    assert runs() == 2
    # The page can start it, and then its new run counts.
    {:ok, ticket} = Board.ticket("example/repo", 1)
    assert {:ok, new} = Work.start_steps(ticket, %{})
    settled(new.id)
    assert {:ok, %{started: false}} = Act.start("example/repo", "1", %{})
    {:ok, _} = Act.stop("example/repo", "1")
    assert Questions.all(new) == []
    # A later second, so that the new run is the newest one.
    Repo.update!(Ecto.Changeset.change(Work.get(new.id), started_at: ~U[2030-01-01 00:00:00Z]))
    assert {:ok, %{started: true, run: %{id: id}}} = Act.start("example/repo", "1", %{})
    settled(id)
  end

  test "K31-AC7 a stop between the refusal of the gate and its read", %{root: root} do
    quiet!(root)
    run = run!(1, [mode: "steps", step: 12], [{12, "program", "working", []}])
    [attempt] = Attempts.list(run)
    folder = Path.join([Work.home(), ".koba/runs", run.id, attempt.id])
    File.mkdir_p!(folder)
    text = "mise.toml is not in the plan"
    missing = [%{name: "control", step: nil, text: text}]

    result = %{
      status: 3,
      handoff: %{summary: text},
      proof: %{result: "missing", missing: missing}
    }

    line = Jason.encode!(%{event: "program", at: 1, result: result})
    File.write!(Path.join(folder, "events.jsonl"), line <> "\n")

    # The line is there, and it is a refusal, but nobody read it.
    {:ok, lines} = Work.file(run, ".koba/runs/#{run.id}/#{attempt.id}/events.jsonl")
    assert {%{state: "returned"}, nil} = Koba.Work.Outcome.read(lines, attempt)
    assert {:ok, %{run: %{state: "stopped"}}} = Act.stop("example/repo", "1")
    assert [%{state: "stopped", proof: nil}] = Attempts.list(run)
    assert Questions.all(run) == []

    words = %{"message" => "The plan names mise.toml", "step" => 5}

    for fields <- [%{}, words],
        do: assert({:error, "only_page", _} = Act.start("example/repo", "1", fields))

    assert runs() == 1
    {:ok, ticket} = Board.ticket("example/repo", 1)
    assert {:ok, new} = Work.start_steps(ticket, %{})
    settled(new.id)
  end

  test "K31-AC8 an answer uses the name that the API shows", %{root: _root} do
    ended = [mode: "steps", state: "failed", finished_at: ~U[2026-12-26 11:00:00Z]]
    run = run!(1, ended, [{7, "claude", "done", []}])
    name = "Use /Users/somebody/a.csv"
    answer = &%{"name" => &1, "result" => "Good.", "can_undo" => true}
    recommended = %{"answer" => name, "reason" => "Good."}
    ask!(run, %{"answers" => [answer.(name), answer.("No")], "recommended" => recommended})
    [question] = Questions.open(run)

    assert {:ok, answered} = Act.answer(to_string(question.id), "Use [path]")
    refute inspect(answered) =~ "somebody"
    assert %{answer: ^name, closed_by: "api"} = hd(Questions.all(run))

    # Two names can look the same without their paths.
    run = run!(2, ended, [{7, "claude", "done", []}])
    names = ["Use /tmp/a", "Use /tmp/b"]
    recommended = %{recommended | "answer" => "Use /tmp/a"}
    ask!(run, %{"answers" => Enum.map(names, answer), "recommended" => recommended})
    [question] = Questions.open(run)
    assert {:error, "wrong_answer", _} = Act.answer(to_string(question.id), "Use [path]")
    assert [_] = Questions.open(run)
  end

  test "K31-AC6 an ID that is not one" do
    for id <- ["0", "-1", "a", "", "1 ", "99999999999999999999999"],
        do: assert({:error, "unknown_question", _} = Act.answer(id, "CSV"))
  end

  test "K31-AC17 only known fields with good values" do
    assert {:ok, %{}} = Act.check("start", %{})
    assert {:ok, %{"step" => 20}} = Act.check("start", %{"step" => 20, "place" => "headless"})
    assert {:ok, %{}} = Act.check("stop", %{})
    assert {:ok, %{"answer" => "CSV"}} = Act.check("answer", %{"answer" => "CSV"})

    for {name, body} <- [
          {"start", []},
          {"start", nil},
          {"start", "x"},
          {"start", %{"server" => "mini"}},
          {"start", %{"may_push" => true}},
          {"start", %{"mode" => "single"}},
          {"start", %{"kind" => "none"}},
          {"start", %{"kind" => nil}},
          {"start", %{"place" => "Rex"}},
          {"start", %{"step" => 0}},
          {"start", %{"step" => 21}},
          {"start", %{"step" => "7"}},
          {"start", %{"step" => 7.0}},
          {"start", %{"message" => ""}},
          {"start", %{"message" => " \n"}},
          {"start", %{"message" => "a\0"}},
          {"start", %{"message" => ["a"]}},
          {"stop", %{"force" => true}},
          {"answer", %{}},
          {"answer", %{"answer" => ""}},
          {"answer", %{"answer" => 1}},
          {"answer", %{"answer" => String.duplicate("a", 4_001)}},
          {"answer", %{"answer" => "CSV", "by" => "owner"}}
        ] do
      assert {:error, text} = Act.check(name, body)
      refute text =~ "mini"
    end
  end

  test "K31-AC3 the list has the ticket after the start, and the others stay", %{root: root} do
    quiet!(root)
    tracker!([issue(1), issue(5)])
    assert {:ok, %{started: true, run: %{id: id}}} = Act.start("Example/repo", "5", %{})
    assert Work.get(id).repository == "example/repo"
    assert Enum.map(Observer.report("example/repo").tickets, & &1.number) == [1, 2, 5]
    settled(id)
  end
end
