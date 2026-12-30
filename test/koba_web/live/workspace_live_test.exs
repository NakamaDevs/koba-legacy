defmodule KobaWeb.WorkspaceLiveTest do
  use KobaWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Koba.ApiFixture

  setup do
    start_supervised!(Koba.Jido)
    cycle = %{"source" => "status", "current" => true}

    observe!([
      issue(1, cycle: cycle, priority: 2),
      issue(2, cycle: cycle, priority: 1, board_status: "Awaiting decision")
    ])

    observe!("example/another", [issue(3, cycle: cycle)])
    run!(2, [mode: "steps"], [{9, "program", "failed", [proof: %{"status" => 2}]}])
    :ok
  end

  test "K55-AC4 a ticket, its results and the filtered list share one workspace", %{conn: conn} do
    {:ok, view, _} = live(conn, "/?repo=example%2Frepo")
    assert has_element?(view, "#work-list [data-item='example/repo/1']")
    refute has_element?(view, "#work-list [data-item='example/another/3']")
    view |> element("#view-attention") |> render_click()
    refute has_element?(view, "#work-list [data-item='example/repo/1']")
    view |> element("#work-list [data-item='example/repo/2']") |> render_click()
    assert has_element?(view, "#selected-ticket #evidence-timeline [data-state=failed]")

    assert has_element?(
             view,
             "#selected-ticket #full-ticket[href^='/tickets/example/repo/2?back=']"
           )

    view |> element("#evidence-failures") |> render_click()
    assert has_element?(view, "#view-attention[aria-current=true]")
    assert has_element?(view, "#evidence-failures[aria-current=true]")
    view |> element("#back-to-list") |> render_click()
    refute has_element?(view, "#selected-ticket")
    assert has_element?(view, "#view-attention[aria-current=true]")
    refute has_element?(view, "#work-list [data-item='example/another/3']")
  end

  test "K55-AC4 reload restores the selection and stale links do not change scope", %{conn: conn} do
    {:ok, view, _} = live(conn, "/?repo=example%2Frepo&item=example%2Frepo%2F2")
    assert has_element?(view, "#selected-ticket #evidence")
    assert has_element?(view, "#work-list [data-item='example/repo/2'][aria-current=true]")
    {:ok, missing, _} = live(conn, "/?repo=example%2Frepo&item=example%2Fanother%2F3")
    refute has_element?(missing, "#selected-ticket")
    assert has_element?(missing, "#item-unavailable")
  end

  test "K55-AC5 the shell keeps five primary areas and contextual links", %{conn: conn} do
    for {path, area} <- [
          {"/", "Work"},
          {"/tickets/example/repo/2", "Work"},
          {"/tasks", "Tasks"},
          {"/repository-tasks", "Tasks"},
          {"/releases", "History"},
          {"/runs-review", "History"},
          {"/repositories", "Settings"},
          {"/models", "Settings"}
        ] do
      {:ok, page, _} = live(conn, path)
      assert has_element?(page, "#daily-links a[aria-current=page]", area)
      assert has_element?(page, "#daily-links a:nth-child(5)")
      refute has_element?(page, "#daily-links a:nth-child(6)")
      assert has_element?(page, "#context-nav [aria-current=page]")
      assert has_element?(page, "#skip-nav[href='#content']")
    end
  end

  test "K82-AC11 the compact work bar keeps search and filters in place", %{conn: conn} do
    {:ok, view, _} = live(conn, "/")

    for key <- ~w(focus attention all) do
      assert has_element?(view, "#work-views #view-#{key}")
    end

    assert has_element?(view, "#work-search #work-query")
    assert has_element?(view, "#work-tools-filters[aria-expanded=false]")
    view |> element("#work-tools-filters") |> render_click()
    assert has_element?(view, "#work-tools-filters[aria-expanded=true]")
    assert has_element?(view, "#work-search #work-query")
    view |> element("#view-high") |> render_click()
    assert has_element?(view, "#applied-work-filters", "High priority")
    view |> element("#clear-work-filters") |> render_click()
    refute has_element?(view, "#applied-work-filters")
    assert has_element?(view, "#view-all[aria-current=true]")
  end

  test "K60-AC4 find due work, widen scope and clear filters", %{conn: conn} do
    current = %{"source" => "status", "current" => true}
    today = Date.utc_today()

    observe!("example/time", [
      issue(10, cycle: current, priority: 4, due: Date.add(today, 7)),
      issue(11, cycle: current, priority: 4, due: Date.add(today, 8)),
      issue(12, cycle: current, due: Date.add(today, -1)),
      issue(13, cycle: %{current | "current" => false}, priority: 1)
    ])

    {:ok, view, _} = live(conn, "/?repo=example%2Ftime")
    assert has_element?(view, "#view-focus[aria-current=true]")
    assert has_element?(view, "#work-list [data-item='example/time/10']")
    assert has_element?(view, "#work-list [data-item='example/time/12']", "Overdue")
    refute has_element?(view, "#work-list [data-item='example/time/11']")
    refute has_element?(view, "#work-list [data-item='example/time/13']")
    view |> element("#cycle-filter a", "All open") |> render_click()
    assert has_element?(view, "#work-list [data-item='example/time/13']")
    refute has_element?(view, "#work-list [data-item='example/repo/1']")
    view |> element("#view-all") |> render_click()
    assert has_element?(view, "#work-list [data-item='example/time/11']")
    view |> form("#work-filters", %{"find" => %{"q" => "#11"}}) |> render_change()
    assert has_element?(view, "#work-list [data-item='example/time/11']")
    refute has_element?(view, "#work-list [data-item='example/time/10']")
    view |> element("#clear-work-filters") |> render_click()
    assert has_element?(view, "#work-list [data-item='example/repo/1']")
    assert has_element?(view, "#work-list [data-item='example/time/11']")
    assert has_element?(view, "#work-list [data-item='example/time/13']")
  end

  test "K60-AC4 filtered links never expand a missing repository or malformed item", %{conn: conn} do
    {:ok, view, _} = live(conn, "/?repo=does-not-exist&item=example%2Frepo%2F1")
    assert has_element?(view, "#item-unavailable")
    refute has_element?(view, "#work-list [data-item]")
    {:ok, view, _} = live(conn, "/?q=SYNTHeTIC+2&view=all")
    assert has_element?(view, "#work-list [data-item='example/repo/2']")
    refute has_element?(view, "#work-list [data-item='example/repo/1']")
  end

  test "each view of the priority list says in words what it includes (#128)", %{conn: conn} do
    for {view, words} <- [
          {"focus", "Urgent, high or due within seven days"},
          {"high", "Urgent or high priority."},
          {"due", "Due within seven days"},
          {"attention", "needs attention"},
          {"decisions", "Only recorded decisions"},
          {"active", "Work goes on"},
          {"all", "Each open ticket"}
        ] do
      {:ok, page, _} = live(conn, "/?view=#{view}")
      assert {view, has_element?(page, "#work-scope", words)} == {view, true}
    end
  end

  test "K60-AC5 a board status by itself is not a product decision", %{conn: conn} do
    {:ok, view, _} = live(conn, "/?view=decisions")
    assert has_element?(view, "#view-decisions[aria-current=true]")
    refute has_element?(view, "#work-list [data-item]")
  end

  test "K60-AC5 the latest attempt overrides a stale working signal", %{conn: conn} do
    {:ok, view, _} = live(conn, "/?view=attention")
    assert has_element?(view, "#work-list [data-item='example/repo/2']", "Step 9 failed")
    [run] = Koba.Work.runs("example/repo", 2)
    attempts = Koba.Work.Attempts.list(run)
    {:ok, _} = Koba.Work.Attempts.start(run, attempts, 9, "program", state: "done")
    send(view.pid, :work_changed)
    refute has_element?(view, "#work-list [data-item='example/repo/2']")
    view |> element("#view-active") |> render_click()
    assert has_element?(view, "#work-list [data-item='example/repo/2']")
  end

  test "K82-AC1 a new result or filter keeps the chosen evidence and list scope", %{conn: conn} do
    {:ok, view, _} = live(conn, "/?repo=example%2Frepo&view=attention&item=example%2Frepo%2F2")
    view |> element("#evidence-failures") |> render_click()
    [run] = Koba.Work.runs("example/repo", 2)
    attempts = Koba.Work.Attempts.list(run)
    {:ok, _} = Koba.Work.Attempts.start(run, attempts, 9, "program", state: "done")
    send(view.pid, :work_changed)
    refute has_element?(view, "#work-list [data-item='example/repo/2']")
    assert has_element?(view, "#outside-list")
    assert has_element?(view, "#selected-ticket #evidence-failures[aria-current=true]")
    assert has_element?(view, "#evidence-timeline [data-state=failed]")
    view |> element("#view-active") |> render_click()
    refute has_element?(view, "#outside-list")
    assert has_element?(view, "#selected-ticket #evidence-failures[aria-current=true]")
    view |> element("#cycle-filter a", "All open") |> render_click()
    assert has_element?(view, "#selected-ticket #evidence-failures[aria-current=true]")
    view |> element("#back-to-list") |> render_click()
    assert has_element?(view, "#view-active[aria-current=true]")
    refute has_element?(view, "#selected-ticket")
  end

  test "K82-AC2 waiting in the queue hides Start and rejects an old start dialog", %{conn: conn} do
    Koba.AgentFixture.agents!()
    {:ok, view, _} = live(%{conn | host: "localhost"}, "/?item=example%2Frepo%2F1")
    view |> element("#selected-ticket [phx-click=work-open]") |> render_click()
    assert has_element?(view, "#start-work-form")
    {:ok, ticket} = Koba.Board.ticket("example/repo", 1)
    {:ok, _} = Koba.Work.Queue.add(ticket, %{"place" => "headless"})
    send(view.pid, :work_changed)
    assert has_element?(view, "#selected-ticket [data-in-queue]")
    refute has_element?(view, "#selected-ticket [phx-click=work-open]")
    refute has_element?(view, "#start-work-form")
    render_click(view, "work-open", %{"repository" => "example/repo", "number" => "1"})
    refute has_element?(view, "#start-work-form")
    assert Koba.Work.runs("example/repo", 1) == []
  end

  test "K82-AC2 the decision list requires a typed reason", %{conn: conn} do
    run = run!(1, [state: "waits", mode: "steps"], [{8, "claude", "waits", []}])
    ask!(run)
    {:ok, view, _} = live(conn, "/?view=decisions")
    assert has_element?(view, "#work-list [data-item='example/repo/1']")
    refute has_element?(view, "#work-list [data-item='example/repo/2']")
  end
end
