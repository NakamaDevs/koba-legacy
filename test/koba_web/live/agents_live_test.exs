defmodule KobaWeb.AgentsLiveTest do
  use KobaWeb.ConnCase, async: false

  import Koba.AgentFixture
  import Phoenix.LiveViewTest

  alias Koba.{Observer, Work}
  alias Koba.Tickets.Issue

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)
    root = agents!()

    issue = %Issue{
      number: 1,
      title: "Synthetic",
      url: "https://example.test/issues/1",
      created_at: ~U[2026-12-14 08:00:00Z],
      board_status: "Todo",
      comments: []
    }

    :ok = Observer.observe("example/repo", fn _ -> {:ok, %{issues: [issue], tags: []}} end)
    %{conn: %{conn | host: "localhost"}, root: root}
  end

  test "K17-AC1 K17-AC3 K17-AC4 start from a list, and help on the ticket", %{
    conn: conn,
    root: root
  } do
    {:ok, view, _} = live(conn, ~p"/tickets?repos=example/repo")
    view |> element("#ticket-example-repo-1 button", "Start") |> render_click()
    assert has_element?(view, "#start-work", "Synthetic")

    # Only a program of Koba pushes, so the form does not have "May push".
    assert has_element?(view, "#start-work-form option[value='1'][selected]")
    refute has_element?(view, "#start-work-form [name='start[may_push]']")
    File.write!(Path.join(root, "hold"), "")

    {:error, {:live_redirect, %{to: to}}} =
      view |> form("#start-work-form", start: %{place: "headless", step: "3"}) |> render_submit()

    assert to == "/tickets/example/repo/1"
    [run] = Work.runs("example/repo", 1)
    assert run.mode == "steps"
    wait_until(fn -> File.exists?(Path.join(root, "claude.steps")) end)

    {:ok, view, _} = live(conn, to)
    assert has_element?(view, "#agent [data-agent-step='3']", "Requirements and spec")
    assert has_element?(view, "#run-step-3[data-step-state=working]", "works now")
    refute has_element?(view, "#agent button", "May push")
    view |> element("#agent button", "Stop the agent") |> render_click()
    assert has_element?(view, "#agent [data-work-state=stopped]")
  end

  test "#168 a run that waits for a correction says so, and the owner continues it", %{
    conn: conn,
    root: root
  } do
    File.write!(Path.join(root, "hold"), "")
    now = DateTime.utc_now(:second)

    # The review made ticket 12 for a cause that makes the active runs wrong.
    Koba.Repo.insert!(%Koba.RunsReview.Group{
      key: "held1",
      kind: "failure",
      repository: "example/repo",
      step: 9,
      title: "Step 9 fails again and again",
      cause: "repository",
      state: "ticket",
      hold: true,
      first_at: now,
      last_at: now,
      updated_at: now,
      ticketed_at: now
    })

    plan =
      Koba.Repo.insert!(%Koba.Planner.Plan{
        repository: "example/repo",
        prompt: "Synthetic",
        state: "ready",
        source: "runs:held1",
        created_at: now
      })

    Koba.Repo.insert!(%Koba.Planner.Item{
      plan_id: plan.id,
      position: 1,
      title: "Synthetic",
      spec: "",
      plan_text: "",
      state: "todo",
      number: "12"
    })

    run =
      Koba.Repo.insert!(%Work.Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "1",
        title: "Synthetic",
        place: "headless",
        mode: "steps",
        clone: root,
        folder: ".",
        branch: "main",
        state: "starting",
        step: 7,
        started_at: now,
        changed_at: now
      })

    reason = Work.Queue.hold(run, 7, [], "program")
    text = Work.Queue.step_text(7, reason)
    Work.update(run, held: "correction", queued_at: DateTime.utc_now(), message: text)

    # Queue & runs says why the run waits and for which ticket, and it has the button.
    {:ok, view, _} = live(conn, ~p"/agents")
    assert has_element?(view, "[data-run='#{run.id}']", "waits for the correction of ticket 12")
    assert has_element?(view, "#continue-held-#{run.id}", "Continue without the correction")

    # The page of the ticket says the same.
    {:ok, view, _} = live(conn, ~p"/tickets/example/repo/1")
    assert has_element?(view, "#run-held", "This run waits for a correction")
    assert render(view) =~ "waits for the correction of ticket 12 of example/repo"

    view |> element("#continue-held") |> render_click()
    assert render(view) =~ "The run goes on without the correction."
    assert Koba.Repo.get!(Koba.RunsReview.Group, "held1").continued == [run.id]
    assert Work.Queue.hold(Work.get(run.id), 7, [], "program") == nil
  end

  test "K46-AC13 K61-AC4 K61-AC5 K61-AC7 capacity and execution settings", %{conn: conn} do
    now = DateTime.utc_now()

    run =
      Koba.Repo.insert!(%Work.Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "1",
        title: "Synthetic",
        place: "headless",
        mode: "steps",
        clone: "/synthetic",
        folder: ".worktrees/GH-1",
        branch: "feat/GH-1",
        state: "starting",
        step: 9,
        message: "Step 9 waits for its turn. 1 ticket is before it.",
        queued_at: now,
        started_at: DateTime.truncate(now, :second),
        changed_at: DateTime.truncate(now, :second)
      })

    {:ok, view, _} = live(conn, ~p"/agents")
    assert has_element?(view, "#heavy [data-heavy=waits]", "waits for its turn")
    assert has_element?(view, "[data-run='#{run.id}'] [data-phase=queued]", "in the queue")
    assert has_element?(view, "#heavy-load")
    assert has_element?(view, "#capacity-state[data-cause=ready]")
    assert has_element?(view, "#capacity-cpu", "0%")
    assert has_element?(view, "#queue")
    refute has_element?(view, "#places-form")
    refute has_element?(view, "#heavy-form")
    refute has_element?(view, "#queue-cost")

    render_patch(view, ~p"/agents?view=settings")
    assert has_element?(view, "#places-form")
    assert has_element?(view, "#queue-cost")
    refute has_element?(view, "#queue")
    refute has_element?(view, "#agents")
    refute has_element?(view, "#heavy [data-heavy=waits]")
    assert has_element?(view, "details#capacity-settings:not([open]) #heavy-form")
    view |> form("#heavy-form", heavy: %{places: "3", load: "70"}) |> render_submit()
    assert has_element?(view, "#capacity-ceiling", "3")
    assert %{heavy_steps: 3, load_limit: 70, place: "headless"} = Work.setting()
    view |> form("#heavy-form", heavy: %{places: "0", load: ""}) |> render_submit()
    assert %{heavy_steps: 3, load_limit: 70} = Work.setting()
    view |> form("#heavy-form", heavy: %{places: "", load: ""}) |> render_submit()
    assert %{heavy_steps: nil, load_limit: nil} = Work.setting()

    {:ok, view, _} = live(conn, ~p"/tickets/example/repo/1")
    assert has_element?(view, "#agent-state [data-phase=queued]")
    assert has_element?(view, "#agent", "1 ticket is before it")
  end

  test "K54-AC11 the queue on the page", %{conn: conn} do
    issues =
      for number <- 1..3 do
        %Issue{
          number: number,
          title: "Synthetic #{number}",
          url: "https://example.test/issues/#{number}",
          created_at: ~U[2026-12-14 08:00:00Z],
          board_status: "Todo",
          comments: []
        }
      end

    :ok = Observer.observe("example/repo", fn _ -> {:ok, %{issues: issues, tags: []}} end)
    {:ok, tickets, _} = live(conn, ~p"/tickets?repos=example/repo")

    for number <- 1..3 do
      tickets |> element("#ticket-example-repo-#{number} button", "Start") |> render_click()
      others = if number == 3, do: %{after: "1"}, else: %{}
      form = form(tickets, "#start-work-form", start: Map.merge(%{place: "headless"}, others))
      render_submit(form, %{"queue" => "true"})
      refute has_element?(tickets, "#start-work-form")
      assert has_element?(tickets, "#ticket-example-repo-#{number} [data-in-queue]")
    end

    # Nothing starts before the owner says so.
    assert Work.runs("example/repo", 1) == []
    {:ok, view, _} = live(conn, ~p"/agents")
    assert has_element?(view, "#queue-state[data-queue=off]", "The queue is paused")
    lines = Koba.Repo.all(Koba.Work.QueueLine) |> Map.new(&{&1.number, &1.id})
    assert has_element?(view, "#queue-line-#{lines["3"]}", "Waits until #1 is done")
    assert has_element?(view, "#queue-today li:first-child", "Synthetic 1")

    view |> element("#queue-down-#{lines["1"]}") |> render_click()
    assert_push_event(view, "focus-on", %{id: _})
    assert has_element?(view, "#queue-today li:first-child", "Synthetic 2")
    view |> element("#queue-next-#{lines["3"]}") |> render_click()
    assert has_element?(view, "#queue-today li:first-child", "Synthetic 3")

    view
    |> element("#queue-line-#{lines["2"]} form")
    |> render_change(%{line: lines["2"], due: "later"})

    assert has_element?(view, "#queue-later li", "Koba does not start it")
    view |> element("#queue-line-#{lines["2"]} [phx-click=queue-remove]") |> render_click()
    refute has_element?(view, "#queue-later")

    render_patch(view, ~p"/agents?view=settings")
    view |> form("#queue-cost", cost: "12,5") |> render_submit()
    assert Work.setting().day_cost == 12.5
    view |> form("#queue-cost", cost: "much") |> render_submit()
    assert Work.setting().day_cost == 12.5
    view |> form("#queue-cost", cost: "") |> render_submit()
    assert Work.setting().day_cost == nil

    render_patch(view, ~p"/agents")
    view |> element("#queue-start") |> render_click()
    assert has_element?(view, "#queue-state[data-queue=on]", "The queue works")
    view |> element("#queue-pause") |> render_click()
    assert Work.setting().queue == "off"
  end

  test "K23-AC48 the form says that the repository has no checks", %{conn: conn, root: root} do
    open = fn ->
      {:ok, view, _} = live(conn, ~p"/tickets?repos=example/repo")
      view |> element("#ticket-example-repo-1 button", "Start") |> render_click()
      view
    end

    assert has_element?(open.(), "#start-no-checks", "step 12")
    instructions!(root, %{".koba/steps/09.md" => "Program: make test"})
    refute has_element?(open.(), "#start-no-checks")
  end

  test "K23-AC26 an agent from before the steps keeps its page", %{conn: conn, root: root} do
    {:ok, ticket} = Koba.Board.ticket("example/repo", 1)
    {:ok, run} = Work.start(ticket, %{"place" => "headless", "step" => "3"})
    wait_for(run.id, &(&1.state == "waits"))

    {:ok, view, _} = live(conn, ~p"/tickets/example/repo/1")
    assert has_element?(view, "#agent button", "May push")
    assert has_element?(view, "#agent [data-work-state=waits]", "finished its turn")
    assert has_element?(view, "#agent [data-agent-step='7']", "Tests and code")
    assert has_element?(view, "#agent [data-agent-message]", "Which color?")

    # Git and the board still say step 1.
    assert has_element?(view, "#steps [aria-current=step]", "7. Tests and code")
    {:ok, list, _} = live(conn, ~p"/tickets")
    assert has_element?(list, "#ticket-example-repo-1 [data-step='7']")

    assert has_element?(
             list,
             "#ticket-example-repo-1 [data-column=agent] [data-work-state=waits]"
           )

    refute has_element?(list, "#ticket-example-repo-1 button", "Start")

    view |> form("#say-#{run.id}", text: "Blue", step: "8") |> render_submit()
    wait_for(run.id, &(&1.cost == 0.5))
    assert read(root, "claude.prompt") =~ "Go to step 8"

    view |> element("#agent button", "Stop the agent") |> render_click()
    assert has_element?(view, "#agent [data-work-state=stopped]")
  end

  test "K17-AC2 K17-AC5 the default place, and the terminal", %{conn: conn, root: root} do
    {:ok, view, _} = live(conn, ~p"/agents?view=settings")
    _ = :sys.get_state(view.pid)
    wait_until(fn -> has_element?(view, "[data-server=mini]") end)

    view
    |> form("#places-form",
      setting: %{place: "rex", server: "mini", folders: %{"mini" => root <> "/workspace"}}
    )
    |> render_submit()

    assert %{place: "rex", server: "mini"} = Work.setting()

    {:ok, view, _} = live(conn, ~p"/tickets/example/repo/1")
    view |> element("button", "Start") |> render_click()
    assert has_element?(view, "#start-work-form input[value=rex][checked]")
    assert has_element?(view, "#start-work-form option[value=mini][selected]")
    File.write!(Path.join(root, "nosession"), "")
    view |> form("#start-work-form", start: %{step: "2"}) |> render_submit()

    [run] = Work.runs("example/repo", 1)
    wait_for(run.id, & &1.block)
    {:ok, view, _} = live(conn, ~p"/tickets/example/repo/1")
    view |> element("#agent button", "Show the terminal") |> render_click()
    wait_until(fn -> has_element?(view, "[data-screen]", "1. Yes") end)
    # The session of a step takes no keys, but an agent with one conversation does.
    refute has_element?(view, "#agent button[phx-value-key]")
    assert :ok = Work.stop(run)
    {:ok, ticket} = Koba.Board.ticket("example/repo", 1)
    {:ok, conversation} = Work.start(ticket, %{"place" => "rex", "server" => "mini"})
    wait_for(conversation.id, & &1.block)
    {:ok, view, _} = live(conn, ~p"/tickets/example/repo/1")
    view |> element("#agent button", "Show the terminal") |> render_click()
    wait_until(fn -> has_element?(view, "#agent button[phx-value-key='1']") end)
    view |> element("#agent button[phx-value-key='1']") |> render_click()
    assert read(root, "rex.log") =~ "-S mini send-key -s session:1 -b block:1 1\n"
  end

  test "K20-AC1 the page says that the default place is also for plans and reports", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/agents?view=settings")
    assert has_element?(view, "#places", "also for plans and for the reports of reviews")
    assert has_element?(view, "#places", "always on this computer")
  end

  test "K17-AC9 only the owner says that a repository has trust", %{conn: conn, root: root} do
    File.write!(Path.join(root, "silent"), "")
    File.write!(Path.join(root, "trust"), "")
    {:ok, ticket} = Koba.Board.ticket("example/repo", 1)
    {:ok, run} = Work.start(ticket, %{"place" => "rex"})
    wait_for(run.id, & &1.session)
    look_for(run.id, &(&1.state == "asks"))

    # The question is on the page without a click, and Koba sent no key.
    {:ok, view, _} = live(conn, ~p"/tickets/example/repo/1")
    wait_until(fn -> has_element?(view, "#decision button", "Yes, I trust this repository") end)
    refute read(root, "rex.log") =~ "send-key"

    view |> element("#decision button", "Yes, I trust this repository") |> render_click()
    assert read(root, "rex.log") =~ "block:1 down"
    assert read(root, "rex.log") =~ "block:1 enter"
  end

  test "K21-AC1 K21-AC2 the message is formatted, and the lists have it in one line", %{
    conn: conn
  } do
    {:ok, ticket} = Koba.Board.ticket("example/repo", 1)
    {:ok, run} = Work.start(ticket, %{"place" => "headless"})
    run = wait_for(run.id, &(&1.cost == 0.25))
    Work.update(run, message: "**Bold** <script>alert(1)</script>\n\n- `one`")

    {:ok, view, _} = live(conn, ~p"/tickets/example/repo/1")
    assert has_element?(view, "[data-agent-message] strong", "Bold")
    assert has_element?(view, "[data-agent-message] li code", "one")
    refute has_element?(view, "[data-agent-message] script")
    refute has_element?(view, "[data-agent-message].whitespace-pre-wrap")

    {:ok, view, _} = live(conn, ~p"/agents")
    assert has_element?(view, "[data-run] p", "Bold <script>alert(1)</script> one")
  end

  test "K17-AC6 the owner changes a step", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/steps?repo=example/repo")
    view |> form("#step-example-repo-7 form", text: "Test first") |> render_submit()
    assert has_element?(view, "#step-example-repo-7", "yours, for this repository")
    assert Work.Steps.get("example/repo", 7).instructions == "Test first"
    view |> element("#step-example-repo-7 button", "Remove my text") |> render_click()
    assert has_element?(view, "#step-example-repo-7", "text of Koba")
  end

  test "K19-AC10 each step shows its base text and its files", %{conn: conn, root: root} do
    :ok = Work.Steps.save("example/repo", 7, "Test in the evening", false)

    instructions!(root, %{
      ".koba/steps/07.md" => "Test first",
      ".koba/steps/18.md" => "Skip this step.",
      "apps/web/.koba/steps/07.md" => "Test the <b>page</b>"
    })

    {:ok, view, _} = live(conn, ~p"/steps?repo=example/repo")
    step = "#step-example-repo-7"
    assert has_element?(view, "#{step} [data-base]", "Test in the evening")
    assert has_element?(view, step, "yours, for this repository, only in Koba")
    assert has_element?(view, "#{step} [data-file='.koba/steps/07.md']", "Test first")

    child = "#{step} [data-file='apps/web/.koba/steps/07.md']"
    assert has_element?(view, child, "apps/web/.koba/steps/07.md")
    assert has_element?(view, child, "Test the <b>page</b>")
    assert has_element?(view, "#step-example-repo-18 [data-skipped]")
    refute has_element?(view, "#{step} [data-skipped]")
    refute has_element?(view, "#step-example-repo-8 [data-file]")

    # The form changes only the text in Koba.
    view |> form("#{step} form", text: "Test at noon") |> render_submit()
    assert has_element?(view, "#{step} [data-base]", "Test at noon")
    assert has_element?(view, "#{step} [data-file='.koba/steps/07.md']", "Test first")
    view |> element("#{step} button", "Remove my text") |> render_click()
    assert has_element?(view, "#{step} [data-file='.koba/steps/07.md']", "Test first")

    {:ok, view, _} = live(conn, ~p"/steps")
    refute has_element?(view, "[data-file]")
  end

  test "K19-AC9 the page shows the error of a file, and the texts of Koba", %{
    conn: conn,
    root: root
  } do
    instructions!(root, %{".koba/steps/07.md" => String.duplicate("a", 4_001)})
    {:ok, view, _} = live(conn, ~p"/steps?repo=example/repo")
    assert has_element?(view, "#steps-error", ".koba/steps/07.md is too long")
    assert has_element?(view, "#step-example-repo-7 [data-base]", Work.Steps.default(7))

    {:ok, view, _} = live(conn, ~p"/tickets/example/repo/1")
    view |> element("button", "Start") |> render_click()
    view |> form("#start-work-form", start: %{place: "headless"}) |> render_submit()
    assert has_element?(view, "#start-work", ".koba/steps/07.md is too long")
    assert Work.runs("example/repo", 1) == []
  end

  test "K19 the page says why it has no files", %{conn: conn, root: root} do
    clone = Path.join(root, "workspace/repo")
    Koba.GitFixture.git!(clone, ~w(update-ref -d refs/remotes/origin/main))
    {:ok, view, _} = live(conn, ~p"/steps?repo=example/repo")
    assert has_element?(view, "#steps-note", "no default branch")
  end

  test "K17-AC7 a device without a person starts nothing", %{conn: conn} do
    device = fn conn, headers ->
      conn = %{conn | host: "mac.example.ts.net"}
      Enum.reduce(headers, conn, fn {name, value}, conn -> put_req_header(conn, name, value) end)
    end

    forwarded = {"x-forwarded-for", "100.64.0.9"}

    {:ok, view, _} = conn |> device.([forwarded]) |> live(~p"/tickets/example/repo/1")
    refute has_element?(view, "button", "Start")
    render_click(view, "work-open", %{"repository" => "example/repo", "number" => "1"})
    refute has_element?(view, "#start-work")

    {:ok, view, _} =
      conn
      |> device.([forwarded, {"tailscale-user-login", "owner@example.test"}])
      |> live(~p"/tickets/example/repo/1")

    assert has_element?(view, "button", "Start")

    # A foreign name for the address of this computer.
    {:ok, view, _} = live(%{conn | host: "evil.example"}, ~p"/tickets/example/repo/1")
    refute has_element?(view, "button", "Start")
  end
end
