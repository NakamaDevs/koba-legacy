defmodule KobaWeb.RunLocationLiveTest do
  use KobaWeb.ConnCase, async: false

  import Koba.AgentFixture
  import Phoenix.LiveViewTest

  alias Koba.{Observer, Work}
  alias Koba.Tickets.Issue
  alias Koba.Work.{Attempts, RexScope}

  @page "/tickets/example/repo/1"

  setup do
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
    %{root: root}
  end

  defp start! do
    {:ok, ticket} = Koba.Board.ticket("example/repo", 1)
    {:ok, run} = Work.start(ticket, %{"place" => "rex"})
    run = wait_for(run.id, & &1.block)
    wait_until(fn -> :sys.get_state(Work.Server).programs == %{} end)
    {run, _attempt} = attempt!(run)
    run
  end

  # The fixture starts one conversation. This gives it a step attempt in the same tab.
  defp attempt!(run) do
    run = Work.update(run, mode: "steps", state: "working")
    {:ok, run} = RexScope.pin(run)

    fields = [
      state: "working",
      window: "w",
      block: run.block,
      watched_at: DateTime.utc_now(:second)
    ]

    {:ok, attempt} = Attempts.start(run, [], 2, "claude", fields)
    {Work.update(run, RexScope.location(run, run.session, "w", run.block, attempt.id)), attempt}
  end

  test "K76-AC6 the ticket has one closed disclosure with the location and no control", %{
    conn: conn
  } do
    run = start!()
    {:ok, view, _} = live(%{conn | host: "localhost"}, @page)
    assert has_element?(view, "#run-location[data-state=confirmed]")
    refute has_element?(view, "#run-location[open]")
    assert has_element?(view, "#run-location > summary.min-h-11", "Confirmed")

    for name <- ["Computer", "Rex server", "Session", "Block", "Step attempt", "Last observation"],
        do: assert(has_element?(view, "#run-location dt", name))

    assert has_element?(view, "#run-location-session", run.session)
    assert has_element?(view, "#run-location-block", run.block)
    assert has_element?(view, "#run-location [data-action=deploy]", "No workspace")
    # #146: "Check now" is the one control. It only reads Rex. Each other control stays refused.
    assert has_element?(
             view,
             "#run-location button#run-location-check[phx-click=check-location]",
             "Check now"
           )

    refute has_element?(
             view,
             "#run-location :is(button, a, form, input, [phx-click]):not(#run-location-check)"
           )
  end

  test "K76-AC7 a foreign saved ID shows as unknown", %{conn: conn} do
    run = start!()
    Work.update(run, rex_scope: Map.put(run.rex_scope, "workspace_id", "ws-other"))
    {:ok, view, _} = live(%{conn | host: "localhost"}, @page)
    assert has_element?(view, "#run-location[data-state=unknown]")
    assert has_element?(view, "#run-location-session", "Unknown")
    refute view |> element("#run-location") |> render() =~ run.block
  end

  test "K76-AC6 a ticket without a run has no location to show", %{conn: conn} do
    {:ok, view, _} = live(conn, @page)
    refute has_element?(view, "#run-location")
  end

  test "K76-AC6 the page reads the age again without an event of the run", %{conn: conn} do
    run = start!()
    {:ok, view, _} = live(%{conn | host: "localhost"}, @page)
    attempt = run |> Attempts.list() |> Attempts.tab()
    old = DateTime.add(DateTime.utc_now(:second), -600)
    Attempts.update(attempt, watched_at: old)
    send(view.pid, :run_location)
    assert has_element?(view, "#run-location[data-state=stale]", "Stale")
  end
end
