defmodule KobaWeb.WorkResultsTest do
  use KobaWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Koba.ApiFixture

  alias Koba.Delivery.Targets
  alias Koba.Workflow

  setup do
    start_supervised!(Koba.Jido)
    observe!([issue(7, cycle: %{"source" => "status", "current" => true}, priority: 1), issue(8)])
    :ok
  end

  test "K82-AC3 the work list and full ticket show the correction and pending destinations", %{
    conn: conn
  } do
    {policy, receipts} = Targets.demo_inputs("example/repo", 7)

    proof = %{
      "status" => 0,
      "commit" => policy["revision"],
      "delivery_policy" => policy,
      "delivery_receipts" => receipts
    }

    at = DateTime.utc_now(:second)

    run!(7, [mode: "steps", state: "ended", finished_at: at], [
      {9, "program", "failed", [finished_at: at, proof: %{"status" => 1}]},
      {9, "program", "done",
       [finished_at: at, proof: proof, handoff: %{"summary" => "All 300 rows survived."}]}
    ])

    for path <- ["/?item=example%2Frepo%2F7", "/tickets/example/repo/7"] do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#last-outcome", "All 300 rows survived.")
      assert has_element?(view, "#recovered-attempt", "Passed on retry")
      assert has_element?(view, "#delivery-targets [data-target=store]", "In review")
      assert has_element?(view, "#delivery-targets [data-target=server]", "Reported")
      assert has_element?(view, "#delivery-targets [data-target=homebrew]", "Failed")
      refute has_element?(view, "#delivery-targets", "Accepted")
      view |> element("#evidence-failures") |> render_click()
      assert has_element?(view, "#last-outcome", "All 300 rows survived.")
      assert has_element?(view, "#evidence-timeline [data-state=failed]")
    end

    {:ok, view, _} = live(conn, "/")
    assert has_element?(view, "#work-list [data-item='example/repo/7']", "All 300 rows survived.")
    {:ok, other, _} = live(conn, "/tickets/example/repo/8")
    refute has_element?(other, "#delivery-targets")
    refute has_element?(other, "#last-outcome")
  end

  test "K82-AC3 a live ticket shows the Jido plan and independent checks as work advances", %{
    conn: conn
  } do
    plan = Workflow.demo("example/repo", 7)
    {:ok, _} = Workflow.start(plan)
    {:ok, view, _} = live(conn, "/?item=example%2Frepo%2F7")
    assert has_element?(view, "#ticket-checks [data-check=api][data-status=ready]")
    assert has_element?(view, "#ticket-checks [data-check=web][data-status=ready]")
    assert has_element?(view, "#ticket-checks [data-check=join][data-status=waiting]")
    assert {:ok, _} = Workflow.advance(plan["id"], 1)
    send(view.pid, :work_changed)
    assert has_element?(view, "#ticket-checks [data-check=api][data-status=passed]")
    assert has_element?(view, "#ticket-checks [data-check=join][data-status=ready]")
    refute has_element?(view, "#delivery-targets")
  end

  test "K82-AC5 show the project status beside check results without an empty warning", %{
    conn: conn
  } do
    observe!([
      issue(7,
        board_status: "In Progress",
        priority: 1,
        cycle: %{"source" => "status", "current" => true}
      )
    ])

    {:ok, _} = Workflow.start(Workflow.demo("example/repo", 7))

    for path <- ["/?item=example%2Frepo%2F7", "/tickets/example/repo/7"] do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "[data-state-badge]", "In Progress")
      assert has_element?(view, "#ticket-checks")
      refute has_element?(view, "#no-results")
      refute has_element?(view, "#tracker-observation[open]")
    end

    {:ok, view, _} = live(conn, "/?view=active")
    refute has_element?(view, "#work-list [data-item='example/repo/7']")
  end

  test "K82-AC6 an agent sees the work list and checks in the same scope" do
    alias Koba.Api.Pages
    {:ok, _} = Workflow.start(Workflow.demo("example/repo", 7))

    fields = %{
      "name" => "home",
      "view" => "high",
      "q" => "Synthetic",
      "repository" => "example/repo"
    }

    assert {:ok, home} = Pages.read(fields)
    assert [%{item: "example/repo/7", priority: "Urgent"}] = home.parts["work"]
    assert {:ok, other} = Pages.read(%{fields | "repository" => "example/elsewhere"})
    assert other.parts["work"] == []
    assert {:error, "wrong_arguments", _} = Pages.read(%{fields | "view" => "other"})

    assert {:ok, ticket} =
             Pages.read(%{"name" => "ticket", "repository" => "example/repo", "number" => 7})

    assert [%{"id" => "api"}, %{"id" => "web"}, %{"id" => "join"}] = ticket.parts["checks"]
    assert ticket.parts["destinations"] == []

    assert Map.keys(hd(ticket.parts["checks"])) |> Enum.sort() ==
             ~w(attempt id needs reason status wake_at)
  end

  test "K82-AC7 a closed result stays available and drafts respect repository scope", %{
    conn: conn
  } do
    old = DateTime.utc_now() |> DateTime.add(-21, :day) |> DateTime.to_iso8601()

    draft = %{
      "title" => "Draft",
      "url" => "https://example.test/other/pull/1",
      "branch" => "fix",
      "closes" => [],
      "draft" => true,
      "number" => 1,
      "updated_at" => old
    }

    observe!("example/other", [issue(14)])
    :ok = Koba.Pulls.observe(["example/other"], fn _, _ -> {:ok, [draft]} end)
    at = DateTime.utc_now(:second)

    run!(7, [mode: "steps", finished_at: at, state: "ended"], [
      {9, "program", "done", [finished_at: at, handoff: %{"summary" => "42 rows saved"}]}
    ])

    observe!([issue(8)])
    {:ok, view, _} = live(conn, "/?repo=example%2Frepo")

    assert has_element?(
             view,
             "#recent-results [data-result-ticket='example/repo/7']",
             "42 rows saved"
           )

    refute has_element?(view, "#old-drafts a")
    view |> element("#recent-results [data-result-ticket='example/repo/7']") |> render_click()
    assert has_element?(view, "#selected-ticket #last-outcome", "42 rows saved")
    refute has_element?(view, "#selected-ticket [phx-click=work-open]")
    {:ok, other, _} = live(conn, "/?repo=example%2Fother")
    assert has_element?(other, "#old-drafts a")
    refute has_element?(other, "#recent-results [data-result-ticket='example/repo/7']")
    assert {:ok, board} = Koba.Api.Pages.read(%{"name" => "home", "repository" => "example/repo"})
    assert board.parts["old_drafts"] == []
    assert [%{item: "example/repo/7", summary: "42 rows saved"}] = board.parts["recent"]
  end

  test "K82-AC12 an outstanding check has the same status in the list and ticket", %{conn: conn} do
    at = DateTime.utc_now(:second)

    run!(7, [mode: "steps", finished_at: at, state: "stopped"], [
      {9, "program", "failed", [finished_at: at, handoff: %{"summary" => "Replay failed"}]}
    ])

    {:ok, view, _} = live(conn, "/?item=example%2Frepo%2F7")

    for container <- ["#work-list", "#work-ticket"] do
      assert has_element?(view, "#{container} [data-work-status=failed]", "Needs repair")
    end
  end

  test "K82-AC8 link a slow step to the recorded attempt in the same repository" do
    data = %{
      sample: 0,
      repairs: [
        %{
          id: "measured",
          item_id: 42,
          status: "open",
          repository: "example/repo",
          number: "7",
          step: 9,
          attempt: "attempt-id",
          run: "run-id",
          observed_seconds: 48,
          baseline_seconds: 12,
          revision: "81f85af" <> String.duplicate("0", 33)
        }
      ]
    }

    args = %{sample: {:ready, data}, repository: "example/repo"}
    html = render_component(&KobaWeb.DeliveryComponents.timings/1, args)
    doc = LazyHTML.from_fragment(html)
    # #145: the line of a repair shows the revision of its attempt.
    assert doc |> LazyHTML.query("#repair-measured [data-repair-revision]") |> LazyHTML.text() =~
             "Commit 81f85af"

    [link, draft] = doc |> LazyHTML.query("#repair-measured a") |> LazyHTML.attribute("href")
    assert draft == "/plan?repos=example%2Frepo#plan-item-42"
    assert link =~ "/tickets/example/repo/7?"
    assert link =~ "attempt=attempt-id"

    html =
      render_component(&KobaWeb.DeliveryComponents.timings/1, %{
        args
        | repository: "example/other"
      })

    assert html |> LazyHTML.from_fragment() |> LazyHTML.query("#repair-measured") |> Enum.empty?()
  end

  test "#190 #145 the timing shows the failure rate, each window, and health that is not known" do
    from = ~U[2026-12-01 08:00:00Z]
    to = ~U[2026-12-30 16:39:00Z]
    metric = %{sample: 4, p50: 12.0, p90: 20.0, p95: 30.0, first_at: from, last_at: to}

    data = %{
      sample: 5,
      failures: 1,
      ended: 4,
      failure_rate: 0.25,
      retries: 2,
      first_at: from,
      last_at: to,
      observed_at: to,
      duration: metric,
      queue: %{sample: 0, p50: nil, p95: nil, first_at: nil, last_at: nil},
      cost: %{sample: 0, micros: nil, first_at: nil, last_at: nil},
      tokens: %{sample: 2, total: 1507, first_at: from, last_at: to},
      steps: [
        %{step: 7, sample: 5, failures: 1, failure_rate: 0.25, retries: 2, duration: metric}
        |> Map.put(:queue, %{sample: 0})
      ],
      health: [
        %{
          repository: "example/repo",
          pages: 1,
          sample: 3,
          good: 2,
          healthy: false,
          first_at: from,
          last_at: to
        },
        %{
          repository: "example/new",
          pages: 1,
          sample: 0,
          good: 0,
          healthy: nil,
          first_at: nil,
          last_at: nil
        }
      ]
    }

    range = "2026-12-01 08:00 UTC to 2026-12-30 16:39 UTC"

    render = fn args ->
      render_component(&KobaWeb.DeliveryComponents.timings/1, args) |> LazyHTML.from_fragment()
    end

    text = fn doc, selector -> doc |> LazyHTML.query(selector) |> LazyHTML.text() end
    doc = render.(%{sample: {:ready, data}})

    assert text.(doc, "#work-failures") =~ "25.0% · 1 of 4 ended attempts"
    assert text.(doc, "#work-window") =~ range
    assert text.(doc, "#work-duration") =~ "4 samples · " <> range
    assert text.(doc, "#work-tokens") =~ "2 samples · " <> range
    assert text.(doc, "#work-step-7") =~ "1 · 25.0%"
    assert text.(doc, "#work-health [data-health='example/repo']") =~ "3 reads · " <> range
    assert text.(doc, "#work-health [data-health='example/repo']") =~ "Not healthy · 2 of 3 good"
    assert text.(doc, "#work-health [data-health='example/new']") =~ "Not known"
    assert text.(doc, "#work-health") =~ ~r/User-visible checks\s*Not known/

    # No project names a health page: Koba says exactly that, and not that all is good.
    doc = render.(%{sample: {:ready, %{data | health: []}}})
    assert text.(doc, "#work-health") =~ ~r/Application health\s*No project names a health page/

    # Koba could not read the list of the health pages.
    doc = render.(%{sample: {:ready, %{data | health: nil}}})
    assert text.(doc, "#work-health") =~ ~r/Application health\s*Not known/
  end

  setup {Koba.FolderFixture, :folder}

  test "K82-AC4 Work follows the cached DuckDB sample and keeps unknown waits separate", %{
    conn: conn,
    tmp_dir: dir
  } do
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    {:ok, view, _} = live(conn, "/")
    assert has_element?(view, "#work-timing[data-state=unavailable]")
    at = DateTime.utc_now(:second)

    run!(7, [mode: "steps"], [
      {7, "program", "done", [started_at: DateTime.add(at, -12), finished_at: at]}
    ])

    Koba.Analytics.Collector.subscribe()

    config = %{
      path: Path.join(dir, "timings.duckdb"),
      executable: System.get_env("KOBA_DUCKDB") || System.find_executable("duckdb"),
      timeout: 10_000
    }

    start_supervised!(
      {Koba.Analytics.Collector, config: config, workspace: "synthetic", interval: 5}
    )

    assert_receive :analytics_updated, 10_000
    assert has_element?(view, "#work-timing[data-state=ready]", "1 attempt")
    assert has_element?(view, "#work-duration", "12 s")
    assert has_element?(view, "#work-delay", "Unknown")
  end
end
