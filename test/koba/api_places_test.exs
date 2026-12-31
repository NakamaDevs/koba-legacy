defmodule Koba.ApiPlacesTest do
  @moduledoc "The second part of the pages for MCP. See `docs/specs/k52-read-everything-through-mcp.md`."
  use KobaWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Koba.ApiFixture
  import Koba.CheckpointFixture, only: [checkpoint!: 3, id: 1]
  import Koba.GitFixture, only: [repository!: 2]
  import Koba.TranscriptFixture, only: [human: 2, text: 1]
  import Phoenix.LiveViewTest

  alias Koba.Api.Pages
  alias Koba.{Computers, Notices, Observer, Repo, Sessions, SignIn, Work, Workspace}
  alias Koba.Planner.{Item, Plan}
  alias Koba.Tasks.Catalog

  setup {Koba.FolderFixture, :folder}

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)
    key!()
    %{conn: %{conn | host: "localhost"}}
  end

  # The answer as a client gets it.
  defp page(name, fields \\ %{}) do
    assert {:ok, answer} = fields |> Map.put("name", name) |> Pages.read()
    text = Jason.encode!(answer)
    assert byte_size(text) <= 30_000
    Jason.decode!(text)
  end

  defp missing(name, fields),
    do: assert({:error, "not_found", _} = fields |> Map.put("name", name) |> Pages.read())

  test "K52-AC11 one ticket", %{conn: conn} do
    observe!([issue(1), issue(2)])

    run!(1, [state: "stopped", finished_at: ~U[2026-12-26 11:00:00Z]], [])

    run =
      run!(1, [message: "It works in /Users/someone/app", mode: "steps", started_at: later()], [
        {7, "claude", "done", said("Made the change")},
        {8, "claude", "working", []}
      ])

    ticket = page("ticket", %{"repository" => "example/repo", "number" => "1"})

    # #139: two attempts without an end overlap until now, so this time is new in each read.
    assert [%{"until" => until}] = ticket["summary"]["overlapping_attempts"]

    same =
      "ticket"
      |> page(%{"repository" => "example/repo", "number" => 1})
      |> Map.put("now", ticket["now"])
      |> update_in(["summary", "overlapping_attempts"], fn [pair] ->
        [%{pair | "until" => until}]
      end)

    assert ticket == same

    assert %{"number" => 1, "title" => "Synthetic 1", "rule" => _, "run" => summary} =
             ticket["summary"]

    assert summary["id"] == run.id
    assert summary["message"] == "It works in [path]"
    assert Enum.any?(ticket["parts"]["steps"], &(&1["summary"] == "Made the change"))
    assert [%{"state" => "stopped"}] = ticket["parts"]["earlier_runs"]

    {:ok, view, _} = live(conn, "/tickets/example/repo/1")
    assert has_element?(view, "#agent #earlier-agents", "Earlier agents (1)")
    assert has_element?(view, "#evidence", ticket["summary"]["rule"])

    missing("ticket", %{"repository" => "example/repo", "number" => "99"})
    missing("ticket", %{"repository" => "example/none", "number" => "1"})
  end

  defp later, do: ~U[2026-12-26 12:00:00Z]

  test "K52-AC11 the repositories and their map", %{conn: conn} do
    repository = %{
      "path" => "app",
      "parent" => nil,
      "repository" => "Example/app",
      "submodule" => false,
      "meta" => true,
      "worktrees" => 3,
      "last_commit_at" => "2026-12-20T10:00:00Z",
      "commits" => %{Date.to_iso8601(Date.utc_today()) => 4}
    }

    counts = %{
      "repository" => "Example/app",
      "url" => "https://github.com/Example/app",
      "pushed_at" => "2026-12-21T10:00:00Z",
      "archived" => false,
      "issues" => 32,
      "pulls" => 5,
      "commits" => 0
    }

    :ok =
      Workspace.observe(fn -> %{repositories: [repository], tickets: %{}} end, fn ->
        {:ok, [counts]}
      end)

    answer = page("repositories")

    assert [%{"repository" => "Example/app", "issues" => 32, "worktrees" => 3, "commits" => 4}] =
             answer["parts"]["repositories"]

    {:ok, view, _} = live(conn, "/repositories")
    assert has_element?(view, "#total-issues", to_string(answer["summary"]["totals"]["issues"]))
    assert %{"relations" => _, "repositories" => _} = page("map")["parts"]
  end

  test "K52-AC11 the tasks of the repositories, and the plans", %{conn: conn} do
    task =
      &%{
        "name" => &1,
        "description" => "Synthetic",
        "code" => &2,
        "source" => "mise.toml",
        "depends" => []
      }

    Repo.insert!(%Catalog{
      repository: "example/one",
      tasks: [task.("verify", "mix test"), task.("dev", "mix phx.server")]
    })

    Repo.insert!(%Catalog{repository: "example/two", tasks: [task.("verify", "cargo test")]})

    assert length(page("repository-tasks")["parts"]["tasks"]) == 3
    found = page("repository-tasks", %{"text" => "cargo"})

    assert [%{"repository" => "example/two", "name" => "verify", "code" => "cargo test"}] =
             found["parts"]["tasks"]

    assert [%{"name" => "verify"}, %{}] =
             page("repository-tasks", %{"repository" => "Example/One"})["parts"]["tasks"]

    plan =
      Repo.insert!(%Plan{
        repository: "example/one",
        prompt: "Add a search",
        state: "done",
        created_at: later()
      })

    Repo.insert!(%Item{
      plan_id: plan.id,
      position: 1,
      title: "A search",
      spec: "## Goal",
      plan_text: "## Plan"
    })

    Repo.insert!(%Plan{
      repository: "example/two",
      prompt: "Other",
      state: "done",
      created_at: later()
    })

    assert %{"plans" => [%{"prompt" => "Add a search", "items" => 1}], "items" => [item]} =
             page("plan", %{"repository" => "example/one"})["parts"]

    assert %{"title" => "A search", "spec" => "## Goal", "plan_text" => "## Plan"} = item
    assert length(page("plan")["parts"]["plans"]) == 2
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    {:ok, view, _} = live(conn, "/plan")
    assert render(view) =~ "Add a search"
  end

  test "K52-AC11 K61-AC4 K61-AC5 the agents, the heavy steps, and the models", %{conn: conn} do
    run!(1, [mode: "steps"], [{12, "program", "working", []}])

    waits = [
      mode: "steps",
      step: 12,
      message: "Step 12 waits for its turn.",
      queued_at: ~U[2026-12-26 12:00:00.000000Z]
    ]

    run!(2, waits, [])

    # An API key pays for this try, so its dollars are real (#168).
    ended = [
      model: "claude-haiku-4-5",
      cost: 0.25,
      worked: 60,
      finished_at: later(),
      payment: "API key"
    ]

    run!(3, [state: "ended", finished_at: later()], [{2, "claude", "failed", ended}])

    answer = page("agents")
    assert length(answer["parts"]["agents"]) == 3

    assert %{"heavy_working" => 1, "heavy_waiting" => 1, "heavy_places" => places} =
             answer["summary"]

    assert [
             %{"number" => 1, "state" => "works", "step" => 12},
             %{"number" => 2, "state" => "waits", "reason" => "Step 12" <> _}
           ] =
             answer["parts"]["heavy_steps"]

    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    {:ok, view, _} = live(conn, "/agents")
    assert %{"running" => 1, "maximum" => ^places, "waiting" => 1} = answer["summary"]["capacity"]
    assert has_element?(view, "#heavy-places", "1 running")
    assert has_element?(view, "#capacity-ceiling", to_string(places))
    assert has_element?(view, "#heavy [data-heavy=waits]", "example/repo #2")
    run!(4, [mode: "steps", server: "other"], [{9, "program", "working", []}])

    assert [%{"server" => "other", "running" => 1, "available" => 0}] =
             page("agents")["summary"]["capacity"]["remote"]

    {:ok, view, _} = live(conn, "/agents")
    assert has_element?(view, "[data-capacity-server=other]", "No readings")

    :ok = Work.Models.save(%{"2" => "haiku", "better" => "opus"}, true)
    answer = page("models")
    assert %{"after_a_failure" => "opus", "short_reviews" => true} = answer["summary"]

    assert [%{"step" => "2. " <> _, "model" => "haiku"}] =
             Enum.filter(answer["parts"]["models"], & &1["model"])

    assert [
             %{
               "model" => "claude-haiku-4-5",
               "tries" => 1,
               "failed" => 1,
               "seconds" => 60,
               "cost" => 0.25
             }
           ] =
             answer["parts"]["costs"]

    {:ok, view, _} = live(conn, "/models")
    assert has_element?(view, "[data-row='2 claude-haiku-4-5']", "$0.25")
  end

  test "K54-AC12 the queue of the page, and why each ticket waits", %{conn: conn} do
    line = fn number, position, changes ->
      Repo.insert!(
        struct!(
          %Work.QueueLine{
            repository: "example/repo",
            number: to_string(number),
            title: "Ticket #{number}",
            position: position,
            added_at: DateTime.utc_now()
          },
          changes
        )
      )
    end

    line.(5, 1, after: "6")
    line.(6, 2, [])
    line.(7, 0, due: "later")
    line.(8, 0, done_at: DateTime.utc_now(), ended_at: DateTime.utc_now())
    :ok = Work.save_setting(day_cost: 12.5)

    answer = page("agents")

    assert %{"queue" => "The queue is paused", "queue_cost_limit" => 12.5} = answer["summary"]

    assert [
             %{
               "number" => 5,
               "state" => "waits",
               "after" => 6,
               "text" => "Waits until #6 is done"
             },
             %{"number" => 6, "text" => "Waits until you start the queue"},
             %{"number" => 7, "due" => "later"},
             %{"number" => 8, "state" => "ended", "text" => "Done"}
           ] = answer["parts"]["queue"]

    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    {:ok, view, _} = live(conn, "/agents")
    assert has_element?(view, "#queue-state", answer["summary"]["queue"])

    for %{"text" => text, "number" => number} <- answer["parts"]["queue"],
        do:
          assert(
            has_element?(view, "#queue li", "example/repo ##{number}: Ticket #{number} #{text}")
          )

    # A read starts nothing.
    assert Work.setting().queue == "off"
  end

  test "K52-AC14 the notifications, and a read changes none", %{conn: conn} do
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    file = Path.join(Work.home(), "koba.json")

    File.write!(
      file,
      Jason.encode!(%{
        "schema_version" => 1,
        "discord" => %{
          "url" => "https://oshaberi.example.com",
          "guild" => "12345",
          "threads" => %{"repo" => "67890"}
        },
        "repositories" => [%{"repository" => "example/repo"}, %{"repository" => "example/other"}]
      })
    )

    :ok = Workspace.read_config(file)

    for number <- 1..2 do
      run = run!(number, [mode: "steps", state: "waits"], [{7, "claude", "done", []}])
      ask!(run)
      :ok = Work.Notice.stopped(run, :question)
    end

    [second, first] = Notices.open(10)
    Notices.finish(first.id)

    message =
      Repo.insert!(%Notices.Message{
        kind: "stop",
        next_at: DateTime.utc_now(:second),
        text: "x",
        key: "k",
        state: "failed",
        error: "No answer"
      })

    second |> Ecto.Changeset.change(message_id: message.id) |> Repo.update!()
    before = {Repo.all(Notices.Notice), Repo.all(Notices.Message)}

    answer = page("notifications")
    assert %{"open" => 1, "state" => "open"} = answer["summary"]

    assert [%{"number" => 2, "kind" => "question", "state" => "new", "delivery" => delivery}] =
             answer["parts"]["notifications"]

    assert %{"state" => "failed", "error" => "No answer", "url" => nil} = delivery

    assert [
             %{"repository" => "example/repo", "thread" => "repo", "on" => false},
             %{"place" => nil}
           ] =
             answer["parts"]["discord"]

    assert [%{"number" => 1, "state" => "done"}] =
             page("notifications", %{"state" => "done"})["parts"]["notifications"]

    assert {Repo.all(Notices.Notice), Repo.all(Notices.Message)} == before

    {:ok, view, _} = live(conn, "/notifications")
    assert has_element?(view, "#notices [data-notice=question]", "example/repo #2")
    assert has_element?(view, "#notices [data-delivery=failed]", "No answer")
  end

  test "K52-AC11 the instructions of the steps" do
    observe!([issue(1)])
    assert length(page("steps")["parts"]["steps"]) == 20

    assert page("steps", %{"repository" => "Example/Repo"})["summary"]["repository"] ==
             "example/repo"

    missing("steps", %{"repository" => "example/none"})
  end

  test "K52-AC11 the failures and the numbers of Jido, without a private text", %{conn: conn} do
    start_supervised!(Koba.Tickets.Activity)
    assert %{"parts" => %{"failures" => []}} = page("jido")

    Koba.JidoFixture.refuse!("INSERT")
    capture_log(fn -> assert {:error, _} = Koba.JidoFixture.save(7) end)
    Koba.JidoFixture.activity()

    answer = page("jido")
    assert %{"turns" => _, "saves" => %{"failures" => 1}, "already" => 0} = answer["summary"]
    assert answer["summary"]["idle_minutes"] == Koba.Jido.idle_minutes()

    assert [%{"agent" => "example/repo#7", "number" => 7, "reason" => reason}] =
             answer["parts"]["failures"]

    {:ok, view, _html} = live(conn, "/jido")
    assert has_element?(view, "#failures li", reason)
    for text <- Koba.JidoFixture.private(), do: refute(Jason.encode!(answer) =~ text)
  end

  test "K52-AC11 the computers, without a key", %{conn: conn} do
    start_supervised!(Computers.Connections)
    {:ok, code} = Computers.new_code("laptop", DateTime.utc_now())
    hash = Computers.hash("the key")

    {:ok, id} =
      Computers.add(
        code.text |> String.replace("-", "") |> Computers.hash(),
        hash,
        DateTime.utc_now()
      )

    clone = %{
      "folder" => "work/app",
      "repository" => "example/app",
      "branch" => "main",
      "changes" => 0,
      "last_commit_at" => "none",
      "worktrees" => [],
      "worktrees_outside" => 0
    }

    :ok =
      Computers.save_state(
        id,
        %{version: "0.30.0", rex: "off", clones: [clone]},
        DateTime.utc_now()
      )

    answer = page("computers")

    assert [
             %{
               "computer_id" => ^id,
               "root" => "work",
               "folder" => "work/app",
               "status" => "offline",
               "copies" => 1
             }
           ] = answer["parts"]["targets"]

    assert [%{"id" => ^id, "name" => "laptop", "connected" => false, "clones" => 1}] =
             answer["parts"]["computers"]

    one = page("computer", %{"id" => id})
    assert [%{"folder" => "work/app"}] = one["parts"]["clones"]
    refute inspect({answer, one}) =~ hash
    {:ok, view, _} = live(conn, "/computers/#{id}")
    assert has_element?(view, "#clones [data-clone='work/app']")

    for id <- ["x", Ecto.UUID.generate()], do: missing("computer", %{"id" => id})
  end

  test "K52-AC12 the sessions have no text of the person", %{conn: conn, tmp_dir: root} do
    app = repository!(Path.join(root, "app"), "git@github.com:Example/app.git")

    session = %{
      id: "a",
      transcript: text([human("SECRET words", 1)]),
      metadata: %{"created_at" => "2026-06-20T10:00:00Z"}
    }

    checkpoint!(app, id(1), [session])
    {:ok, _} = Sessions.observe([{"Example/app", app}])
    {:ok, _} = Sessions.read_titles([{"Example/app", app}])

    {:ok, _view, html} = live(conn, "/sessions")
    assert html =~ "SECRET words"

    list = page("sessions")
    assert %{"summary" => %{"sessions" => 1}, "parts" => %{"sessions" => [%{"id" => id}]}} = list
    one = page("session", %{"id" => to_string(id)})
    assert [%{"checkpoint" => _}] = one["parts"]["checkpoints"]
    refute inspect({list, one}) =~ "SECRET"
    assert page("sessions", %{"repository" => "Example/none"})["parts"]["sessions"] == []
    missing("session", %{"id" => "999999"})
  end

  test "K52-AC11 the sign-ins" do
    now = DateTime.utc_now()

    for {result, n} <- [{"signed_in", 1}, {"refused", 2}] do
      {:ok, id} = SignIn.claim(Ecto.UUID.generate(), DateTime.add(now, n))
      :ok = SignIn.finish(id, result, DateTime.add(now, n))
    end

    assert %{"summary" => %{"good" => 1, "other" => 1}, "parts" => %{"tries" => tries}} =
             page("sign-ins")

    assert Enum.map(tries, & &1["result"]) == ["refused", "signed_in"]
  end

  test "K52-AC13 a failed read is on Home and Tickets, and a setting gives the first view", %{
    conn: conn
  } do
    observe!([
      issue(1, cycle: %{"source" => "status", "current" => true}),
      issue(2, cycle: %{"source" => "status", "current" => false})
    ])

    assert Enum.map(page("tickets")["parts"]["tickets"], & &1["number"]) == [1]
    tracker!(fn _ -> {:error, {:http, 401}} end)

    capture_log(fn ->
      assert [{"example/repo", {:error, _}}] = Observer.read(["example/repo"])
    end)

    {:ok, view, _} = live(conn, "/")
    assert has_element?(view, "#no-answer", "example/repo")

    for name <- ~w(home tickets),
        do:
          assert(
            [%{"repository" => "example/repo", "failed_at" => _}] =
              page(name)["parts"]["failed_reads"]
          )

    file = Path.join(Koba.Work.home(), "koba.json")
    File.write!(file, Jason.encode!(%{"schema_version" => 1, "first_view" => "all"}))
    :ok = Workspace.read_config(file)
    assert [_, _] = page("tickets")["parts"]["tickets"]
    assert page("home")["summary"]["cycle"] == "all"
    assert [_] = page("tickets", %{"cycle" => "current"})["parts"]["tickets"]
  end
end
