defmodule Koba.ApiPagesTest do
  @moduledoc "What MCP reads of each page. See `docs/specs/k52-read-everything-through-mcp.md`."
  use KobaWeb.ConnCase, async: false

  import Koba.ApiFixture
  import Phoenix.LiveViewTest

  alias Koba.Api.{Pages, Tools}
  alias Koba.{Pulls, Repo, Tasks, Workspace}
  alias Koba.Observer.Read
  alias Koba.Tasks.Span
  alias Koba.Tickets.{Rules, Store}

  @limit 30_000
  @day ~U[2026-12-25 07:00:00.000000Z]

  setup do
    start_supervised!(Koba.Jido)
    key!()
    path = Path.join(System.tmp_dir!(), "koba-#{System.unique_integer([:positive])}.json")
    schedule = %{"every" => "day", "at" => "09:00"}
    task = %{"id" => "daily", "name" => "Daily review", "schedule" => schedule}
    File.write!(path, Jason.encode!(%{"schema_version" => 1, "tasks" => [task]}))
    on_exit(fn -> File.rm(path) end)
    :ok = Workspace.read_config(path)
  end

  # The answer as a client gets it.
  defp page(name, fields \\ %{}) do
    fields = Map.put(fields, "name", name)
    assert {:ok, answer} = Pages.read(fields)
    text = Jason.encode!(answer)
    assert byte_size(text) <= @limit
    Jason.decode!(text)
  end

  # All items of a part, with the calls that `more` names.
  defp every(name, part, fields \\ %{}) do
    answer = page(name, Map.merge(%{"part" => part, "offset" => 0}, fields))
    follow(answer, part)
  end

  defp follow(answer, part) do
    items = answer["parts"][part]

    case Enum.find(answer["more"], &(&1["part"] == part)) do
      nil -> items
      %{"next" => %{"name" => name} = next} -> items ++ follow(page(name, next), part)
    end
  end

  defp more(answer, part), do: Enum.find(answer["more"], &(&1["part"] == part))
  defp numbers(items), do: Enum.map(items, & &1["number"])

  defp cycle(current?), do: %{"source" => "status", "current" => current?}

  defp tickets! do
    observe!("example/one", [
      issue(1, cycle: cycle(true), priority: 3),
      issue(2, cycle: cycle(true), priority: 2, due: "2027-01-09", board_status: "In review"),
      issue(3, cycle: cycle(true), priority: 2, due: "2027-01-02"),
      issue(4, cycle: cycle(false), priority: 1),
      issue(5, cycle: cycle(false), board_status: "Awaiting decision")
    ])

    observe!("example/two", [
      issue("APP-1",
        url: "https://example.test/APP-1",
        cycle: %{"source" => nil, "why" => "no_cycles"}
      )
    ])
  end

  # The numbers of the rows of Tickets, in their order.
  defp rows(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("[id^=ticket-example]")
    |> LazyHTML.attribute("id")
    |> Enum.map(&(&1 |> String.split("-", parts: 4) |> List.last()))
  end

  defp span!(run, kind, name, fields) do
    fields = Map.new(fields)
    start = fields[:started_at] || DateTime.add(@day, run.id, :second)

    Repo.insert!(
      struct!(
        %Span{
          run_id: run.id,
          kind: kind,
          name: name,
          state: "done",
          active_at: start,
          started_at: start,
          finished_at: DateTime.add(start, 30, :second)
        },
        fields
      )
    )
  end

  defp check!(run, state, fields) do
    repository = fields[:repository] || "example/one"
    name = fields[:name] || "verify"
    fields = Keyword.drop(fields, [:repository, :name])

    span!(run, "check", name, [subject: "#{repository} #{name}", state: state] ++ fields)
  end

  defp run_of!(state, work) do
    run = Tasks.open("daily", "schedule")
    work.(run)
    Tasks.close(run.id, state, (state == "failed" && "1 of 2 projects have an error") || nil)
    Tasks.get_run("daily", run.id)
  end

  test "K52-AC2 Home has the same tickets in the same order", %{conn: conn} do
    tickets!()

    run =
      run!(3, [repository: "example/one", mode: "steps", state: "waits"], [
        {7, "claude", "done", []}
      ])

    ask!(run)

    for {address, fields} <- [
          {"/", %{}},
          {"/?cycle=all", %{"cycle" => "all"}},
          {"/?cycle=all&order=date", %{"cycle" => "all", "order" => "date"}}
        ] do
      {:ok, view, _} = live(conn, address)
      answer = page("home", fields)
      document = view |> render() |> LazyHTML.from_document()
      waiting = document |> LazyHTML.query("[data-waiting]") |> LazyHTML.attribute("data-waiting")

      assert Enum.map(numbers(answer["parts"]["waiting"]), &to_string/1) == waiting
      assert has_element?(view, "#waiting-for-you", "(#{answer["summary"]["waiting"]})")
      assert has_element?(view, "#agent-questions", "(#{answer["summary"]["questions"]})")
      assert [%{"question" => question}] = answer["parts"]["questions"]
      assert has_element?(view, "#agent-questions", question)

      for project <- answer["parts"]["projects"] do
        id = "#home-" <> String.replace(project["name"], "/", "-")
        assert has_element?(view, id, "#{project["open"]} open ticket")

        for {state, count} <- project["states"],
            do: assert(has_element?(view, "#{id} [data-state=#{state}]", "#{count}"))
      end

      hidden = answer["summary"]["hidden"]
      assert has_element?(view, "#cycle-hidden") == hidden > 0
      if hidden > 0, do: assert(has_element?(view, "#cycle-hidden", "#{hidden} ticket"))
    end
  end

  test "K52-AC2 Tickets has the same tickets in the same order", %{conn: conn} do
    tickets!()

    for {address, fields} <- [
          {"/tickets", %{}},
          {"/tickets?cycle=all", %{"cycle" => "all"}},
          {"/tickets?order=date", %{"order" => "date"}},
          {"/tickets?repos=example/two", %{"repository" => "example/two"}}
        ] do
      {:ok, view, _} = live(conn, address)
      answer = page("tickets", fields)
      assert Enum.map(numbers(answer["parts"]["tickets"]), &to_string/1) == rows(view)
      assert has_element?(view, "#tickets", "(#{answer["summary"]["shown"]})")
      assert answer["more"] == []
    end

    [second | _] = page("tickets")["parts"]["tickets"]

    assert %{"number" => 3, "priority" => "high", "due" => "2027-01-02", "in_cycle" => true} =
             second

    answered = page("tickets", %{"state" => "waiting_answer"})["parts"]["tickets"]
    assert numbers(answered) == [5]
    assert [%{"outside_because" => "answer"}] = answered

    assert %{"summary" => %{"unknown" => true}} =
             page("tickets", %{"repository" => "example/none"})
  end

  test "K52-AC2 closed tickets with a pull request, and tickets with no repository", %{conn: conn} do
    tickets!()
    close!("example/one", 9)

    pull = %{
      "repository" => "example/one",
      "number" => 90,
      "title" => "Correct #9",
      "url" => "https://example.test/pull/90",
      "branch" => "fix/GH-9-synthetic",
      "base" => "main",
      "closes" => [],
      "draft" => false,
      "conflict" => false,
      "review" => nil,
      "checks" => nil,
      "updated_at" => DateTime.to_iso8601(DateTime.utc_now()),
      "merged_at" => nil
    }

    Pulls.observe(["example/one"], fn _, _ -> {:ok, [pull]} end)

    ticket = %{
      "number" => "EX-1",
      "aliases" => [],
      "title" => "No home",
      "url" => "https://example.test/EX-1",
      "project" => %{"id" => "p9", "name" => "Shop"}
    }

    :ok = Koba.Unplaced.observe(fn _config -> {:ok, [ticket]} end)

    for {name, address} <- [{"home", "/"}, {"tickets", "/tickets"}] do
      {:ok, view, _} = live(conn, address)
      answer = page(name)

      assert [%{"number" => 9, "pulls" => [%{"number" => 90}]}] =
               answer["parts"]["closed_with_pulls"]

      assert has_element?(view, ~s(#closed-with-pulls a[href="https://example.test/pull/90"]))
      assert answer["summary"]["unplaced"] == 1
    end

    parts = page("tickets")["parts"]
    assert [%{"number" => "EX-1", "project" => "Shop"}] = parts["unplaced"]

    assert [%{"project" => "Shop", "tickets" => 1, "koba_json" => text}] =
             parts["unplaced_projects"]

    assert text =~ ~s("id": "p9")
  end

  test "K52-AC3 the tasks and one run are those of the page", %{conn: conn} do
    run =
      run_of!("failed", fn run ->
        run = Tasks.step(run, "projects", "done", "2 projects")

        [one, two] =
          Tasks.add_items(run, [
            %{"name" => "One", "url" => "u1"},
            %{"name" => "Two", "url" => "u2"}
          ])

        checks = [
          %{
            "repository" => "example/one",
            "results" => [
              %{
                "name" => "verify",
                "state" => "failed",
                "seconds" => 3,
                "code" => "mix test",
                "output" => "1 failure"
              }
            ]
          },
          %{"repository" => "example/two", "error" => "The copy failed"}
        ]

        one = Tasks.step(one, "checks", "problem", "1 of 1 failed", checks: checks)
        Tasks.step(one, "report", "done", nil, report: "Line one\nLine two")
        Tasks.step(two, "checks", "done")
        parent = span!(run, "project", "One", state: "failed")
        check!(run, "failed", parent_id: parent.id, log: "1 failure")

        span!(run, "report", "Write the report",
          parent_id: parent.id,
          attributes: %{"input tokens" => 100, "output tokens" => 20, "cost in USD" => 0.5}
        )
      end)

    tasks = page("tasks")

    assert [%{"id" => "daily", "run" => %{"state" => "failed"} = last} = daily] =
             tasks["parts"]["reviews"]

    # The schedule and its run carry the ID of the workspace (#122).
    assert "ws-" <> _ = daily["workspace_id"]
    assert last["workspace_id"] == daily["workspace_id"]
    assert length(tasks["parts"]["reads"]) == 6
    {:ok, view, _} = live(conn, "/tasks")

    for task <- tasks["parts"]["reviews"] ++ tasks["parts"]["reads"],
        do: assert(has_element?(view, "#task-#{task["id"]}", task["name"]))

    answer = page("task", %{"id" => "daily"})

    assert answer ==
             Map.put(page("task", %{"id" => "daily", "run" => run.id}), "now", answer["now"])

    {:ok, view, _} = live(conn, "/tasks/daily")
    assert %{"run" => %{"error" => error, "id" => id}, "numbers" => numbers} = answer["summary"]
    assert id == run.id
    assert has_element?(view, "#run-error", error)

    for %{"key" => key, "state" => state} <- answer["summary"]["steps"],
        do: assert(has_element?(view, "#step-#{key}[data-state=#{state}]"))

    assert %{"pieces" => 3, "errors" => 2, "input_tokens" => 100, "output_tokens" => 20} = numbers
    assert has_element?(view, ~s([data-fact="Pieces of work"]), "3")
    assert has_element?(view, ~s([data-fact="Errors"]), "2")
    assert has_element?(view, ~s([data-fact="Tokens in and out"]), "100 / 20")

    assert [%{"check" => "example/one verify", "failed" => 1, "count" => 1}] =
             answer["parts"]["checks"]

    assert [%{"id" => ^id, "state" => "failed"}] = answer["parts"]["runs"]
    assert length(answer["parts"]["code"]) == 4

    assert [%{"name" => "One", "id" => item, "has_report" => true}, %{"name" => "Two"}] =
             answer["parts"]["projects"]

    project = page("project", %{"item" => item})
    assert project["parts"]["report"] == ["Line one", "Line two"]
    assert [%{"name" => "verify", "output" => "1 failure"}] = project["parts"]["checks"]
    assert [%{"repository" => "example/two"}] = project["parts"]["errors"]
  end

  test "K52-AC4 the filters give exactly the pieces that they name" do
    run =
      run_of!("done", fn run ->
        for n <- 1..164 do
          state = if n <= 7, do: "failed", else: "done"

          check!(run, state,
            repository: "example/r#{rem(n, 4)}",
            name: "check-#{n}",
            log: "log #{n}"
          )
        end
      end)

    pieces = fn fields -> every("task", "pieces", Map.merge(%{"id" => "daily"}, fields)) end
    assert length(pieces.(%{})) == 164
    failed = pieces.(%{"state" => "failed"})
    assert Enum.map(failed, & &1["name"]) == for(n <- 1..7, do: "check-#{n}")
    assert length(pieces.(%{"repository" => "Example/R1"})) == 41
    assert [%{"name" => "check-9", "id" => id}] = pieces.(%{"check" => "check-9"})
    assert page("log", %{"item" => id})["parts"]["lines"] == ["log 9"]
    assert page("task", %{"id" => "daily"})["summary"]["numbers"]["pieces"] == 164

    # One finding for each failure, with its log.
    errors = every("errors", "findings")
    assert Enum.sort(Enum.map(errors, & &1["log_end"])) == for(n <- 1..7, do: "log #{n}")
    assert Enum.all?(errors, &(&1["run"] == run.id))
  end

  test "K52-AC5 the same failure is one finding until the check passes" do
    day = &[started_at: DateTime.add(@day, &1, :day)]

    fail =
      &run_of!("done", fn run -> check!(run, "failed", day.(&1) ++ [log: "failure #{&1}"]) end)

    first = fail.(0)
    fail.(1)
    last = fail.(2)

    assert [finding] = page("errors")["parts"]["findings"]

    assert %{
             "id" => id,
             "name" => "verify",
             "repository" => "example/one",
             "state" => "open",
             "count" => 3,
             "first_at" => "2026-12-25T07:00:00Z",
             "last_at" => "2026-12-27T07:00:00Z",
             "log_end" => "failure 2",
             "closed_by" => nil
           } = finding

    assert finding["run"] == last.id
    assert id == Repo.get_by!(Span, run_id: first.id).id

    # A run that somebody stopped says nothing.
    run_of!("stopped", fn run -> check!(run, "stopped", day.(3)) end)
    assert [%{"state" => "open", "count" => 3}] = page("errors")["parts"]["findings"]

    good = run_of!("done", fn run -> check!(run, "done", day.(4)) end)
    run_of!("done", fn run -> check!(run, "done", day.(5)) end)

    assert %{"parts" => %{"findings" => []}, "summary" => %{"open" => 0, "closed" => 1}} =
             page("errors")

    assert [closed] = page("errors", %{"state" => "closed"})["parts"]["findings"]
    assert %{"id" => ^id, "count" => 3, "closed_by" => %{"run" => proof}} = closed
    assert proof == good.id

    fail.(6)
    assert [new] = page("errors")["parts"]["findings"]
    assert new["count"] == 1 and new["id"] != id
    assert [_, ^closed] = page("errors", %{"state" => "all"})["parts"]["findings"]

    # The same check of another repository is another finding.
    run_of!("done", fn run -> check!(run, "failed", repository: "example/two") end)
    assert [_, _] = page("errors")["parts"]["findings"]

    assert [%{"repository" => "example/two"}] =
             page("errors", %{"repository" => "example/two"})["parts"]["findings"]

    assert [_, _] = page("errors", %{"check" => "verify"})["parts"]["findings"]
    assert [] = page("errors", %{"check" => "other"})["parts"]["findings"]
  end

  test "K52-AC5 only the smallest piece is a finding, and a run without one is there too" do
    run_of!("failed", fn run ->
      parent = span!(run, "project", "One", state: "failed")

      span!(run, "report", "Write the report",
        parent_id: parent.id,
        state: "failed",
        log: "No answer"
      )
    end)

    assert %{"findings" => [finding], "runs" => []} = page("errors")["parts"]
    assert %{"name" => "Write the report", "project" => "One", "task" => "daily"} = finding

    run_of!("failed", fn _run -> :ok end)
    assert %{"runs" => [%{"task" => "daily", "error" => "1 of 2" <> _}]} = page("errors")["parts"]
  end

  test "K52-AC6 a log gives its end first, and then all its lines without secrets" do
    # The database can have a log from before a rule of the redaction.
    secret = "ghp_" <> String.duplicate("a", 36)

    lines =
      for n <- 1..3_000,
          do: "line #{n} of /Users/somebody/koba with #{secret} #{String.duplicate("x", 20)}"

    log = Enum.join(lines ++ [String.duplicate("long ", 2_000)], "\n")
    run_of!("done", fn run -> check!(run, "failed", log: log) end)
    [%{"item" => item} = finding] = page("errors")["parts"]["findings"]
    assert String.length(finding["log_end"]) <= 2_100

    answer = page("log", %{"item" => item})
    assert List.last(answer["parts"]["lines"]) =~ "long"

    assert %{"offset" => offset, "total" => total, "next" => %{"offset" => 0}} =
             more(answer, "lines")

    assert offset + length(answer["parts"]["lines"]) == total

    all = every("log", "lines", %{"item" => item})
    assert length(all) == total
    assert Enum.count(all, &String.starts_with?(&1, "line ")) == 3_000
    assert Enum.at(all, 0) =~ "line 1 of [path] with [removed]"
    text = Enum.join(all)
    refute text =~ "ghp_"
    refute text =~ "somebody"
  end

  test "K52-AC7 a large answer keeps its size and says how to read the rest" do
    title = String.duplicate("A long synthetic title ", 12)

    # The table that the pages read. One agent for each of the 1,000 tickets needs minutes.
    for r <- 1..100 do
      tickets =
        for n <- 1..10 do
          issue = issue(n, title: title, url: "https://example.test/#{r}/#{n}")
          Store.dump(issue, Rules.infer(issue, tags: []))
        end

      name = "example/repository-#{r}"
      Repo.insert!(%Read{repository: name, read_at: DateTime.utc_now(:second), tickets: tickets})
    end

    # `page/2` checks the size, and `every/3` reads what is not in the first answer.
    all = %{"cycle" => "all"}
    projects = every("home", "projects", all) ++ every("home", "quiet", all)
    assert projects |> Enum.uniq_by(& &1["name"]) |> length() == 100
    assert page("home", all)["parts"]["quiet"] != []

    answer = page("tickets")

    assert %{"total" => 1_000, "next" => %{"name" => "tickets", "part" => "tickets"}} =
             more(answer, "tickets")

    all = every("tickets", "tickets")
    assert length(all) == 1_000
    assert all |> Enum.uniq_by(&{&1["repository"], &1["number"]}) |> length() == 1_000

    for action <- [:status, :tickets, :questions] do
      assert {:ok, %{data: data}} =
               Tools |> Ash.ActionInput.for_action(action, %{}) |> Ash.run_action()

      assert byte_size(Jason.encode!(data)) <= @limit

      if action == :tickets do
        data = data |> Jason.encode!() |> Jason.decode!()
        assert [%{"total" => 1_000, "next" => next}] = data["more"]
        assert length(follow(page("tickets", next), "tickets")) == 1_000
      end
    end
  end

  test "K52-AC9 a wrong argument or an unknown ID is an error without its value" do
    for {fields, text} <- [
          {%{"name" => "SECRET"}, "name"},
          {%{"name" => 7}, "name"},
          {%{"part" => "tickets"}, "name"},
          {%{"name" => "home", "SECRET" => 1}, "home"},
          {%{"name" => "home", "run" => 1}, "home"},
          {%{"name" => "home", "part" => "SECRET"}, "part"},
          {%{"name" => "home", "offset" => 1}, "part"},
          {%{"name" => "home", "part" => "waiting", "offset" => -1}, "offset"},
          {%{"name" => "home", "part" => "waiting", "offset" => "1"}, "offset"},
          {%{"name" => "home", "cycle" => "SECRET"}, "cycle"},
          {%{"name" => "tickets", "repository" => " "}, "repository"},
          {%{"name" => "tickets", "repository" => String.duplicate("SECRET", 50)}, "repository"},
          {%{"name" => "tickets", "state" => "SECRET"}, "state"},
          {%{"name" => "task"}, "id"},
          {%{"name" => "log", "item" => "SECRET"}, "item"},
          {%{"name" => "log"}, "item"}
        ] do
      assert {:error, message} = Pages.check(fields)
      assert message =~ text
      refute message =~ "SECRET"
      assert {:error, "wrong_arguments", ^message} = Pages.read(fields)
    end

    for fields <- [
          %{"name" => "task", "id" => "none"},
          %{"name" => "task", "id" => "daily", "run" => 99},
          %{"name" => "log", "item" => 99},
          %{"name" => "project", "item" => 99}
        ],
        do: assert({:error, "not_found", _} = Pages.read(fields))
  end

  test "K52-AC1 without a name, the answer is the list of the pages" do
    assert {:ok, answer} = Pages.read(%{})
    pages = answer |> Jason.encode!() |> Jason.decode!() |> get_in(["parts", "pages"])
    assert Enum.map(pages, & &1["name"]) == Pages.names()
    assert Enum.all?(pages, &(&1["about"] != "" and &1["parts"] != []))
  end

  describe "the page of a board" do
    alias Koba.{BoardFixture, Upkeep}

    setup do
      BoardFixture.server!()

      github =
        BoardFixture.github!([
          BoardFixture.issue(1, labels: ["component:server"]),
          BoardFixture.issue(2, labels: ["component:tooling"])
        ])

      %{github: github}
    end

    test "K44-AC6 MCP reads a board, and a read changes nothing", %{github: github} do
      preview = BoardFixture.preview!()
      BoardFixture.forget(github)

      answer = page("board", %{"repository" => "Example/Repo"})
      assert %{"repository" => "example/repo", "schedule" => "Only by hand"} = answer["summary"]
      assert %{"state" => "open", "id" => id, "changes" => 2} = answer["summary"]["preview"]
      assert id == preview.id

      assert [
               %{
                 "number" => 1,
                 "field" => "milestone",
                 "before" => [],
                 "after" => ["Server v1"],
                 "sure" => true,
                 "state" => "proposed"
               },
               %{"number" => 2, "after" => ["Tooling"]}
             ] = answer["parts"]["changes"]

      assert %{"field" => "milestone", "value" => "Server v1", "now" => 0, "after" => 1} in answer[
               "parts"
             ]["counts"]

      assert answer["parts"]["rules"]
             |> Enum.join("\n")
             |> Jason.decode!()
             |> Map.has_key?("milestones")

      assert Upkeep.current("example/repo") == preview
      assert BoardFixture.requests(github) == []
    end

    test "K44-AC6 MCP reads an earlier run, what is left out, and the draft" do
      first = BoardFixture.preview!()
      BoardFixture.accept!(first, ["I1"])
      second = BoardFixture.preview!()
      assert second.id != first.id

      answer = page("board", %{"repository" => "example/repo"})
      assert [%{"id" => id, "state" => "done", "results" => results}] = answer["parts"]["runs"]
      assert id == first.id
      assert results == %{"changed" => 1, "left_out" => 1}
      assert [%{"number" => 2, "after" => ["Tooling"]}] = answer["parts"]["left_out"]

      earlier = page("board", %{"repository" => "example/repo", "run" => first.id})

      assert [%{"state" => "changed", "chosen" => ["Server v1"]}, %{"state" => "left_out"}] =
               earlier["parts"]["changes"]

      assert [%{"what" => "Change", "from" => "this computer"}] =
               earlier["summary"]["preview"]["clicks"]

      assert {:error, "not_found", _} =
               Pages.read(%{"name" => "board", "repository" => "example/repo", "run" => 999_999})
    end

    test "K44-AC6 a board is not a review, and its task has no details" do
      BoardFixture.preview!()
      answer = page("tasks")

      assert [%{"id" => "board:example/repo", "run" => %{"state" => "done"}}] =
               answer["parts"]["boards"]

      assert answer["parts"]["reviews"] == []

      assert {:error, "not_found", _} =
               Pages.read(%{"name" => "task", "id" => "board:example/repo"})

      assert {:error, "not_found", _} =
               Pages.read(%{"name" => "board", "repository" => "example/none"})
    end

    test "K44-AC20 a server has no board" do
      before = Application.get_env(:koba, :server_mode)
      BoardFixture.preview!()
      Application.put_env(:koba, :server_mode, Koba.ServerFixture.settings())
      on_exit(fn -> Application.put_env(:koba, :server_mode, before) end)

      assert {:error, "not_found", _} =
               Pages.read(%{"name" => "board", "repository" => "example/repo"})
    end
  end
end
