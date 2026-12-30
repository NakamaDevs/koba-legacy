defmodule KobaWeb.TicketsLiveTest do
  use KobaWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Koba.Observer
  alias Koba.Tickets.Issue

  setup do
    start_supervised!(Koba.Jido)
    repository = "example/repo"

    issue = fn number, body ->
      %Issue{
        number: number,
        title: "Synthetic #{number}",
        url: "https://example.test/issues/#{number}",
        created_at: ~U[2026-12-14 08:00:00Z],
        board_status: "In Progress",
        comments: [
          %{
            body: body,
            url: "https://example.test/issues/#{number}#c1",
            created_at: ~U[2026-12-15 08:00:00Z]
          }
        ]
      }
    end

    issues = [
      issue.(1, "Mobile 0.7.1 is released. It stays open until the owner confirms on the phone."),
      issue.(2, "Thank you.")
    ]

    :ok =
      Observer.observe(repository, fn _ -> {:ok, %{issues: issues, tags: ["mobile-v0.7.1"]}} end)

    :ok
  end

  test "K1-AC1 the check and its start date are in Waiting for you", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    waiting = view |> element("#waiting-for-you") |> render()

    assert waiting =~ "until the owner confirms on the phone"
    assert waiting =~ "2026-12-15"
    refute waiting =~ "Synthetic 2"
  end

  test "K1-AC2 a board status does not prove that an agent is active", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/tickets")

    assert has_element?(
             view,
             "#ticket-example-repo-2 [data-evidence-state=unknown]",
             "In Progress"
           )
  end

  test "K1-AC6 a ticket shows the rule, the quote, and the source", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/tickets/example/repo/1")
    assert html =~ "owner_action"
    assert html =~ "until the owner confirms on the phone"
    assert has_element?(view, ~s(a[href="https://example.test/issues/1#c1"]))
  end

  test "K1-AC7 the page shows the time of the last good read", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/tickets")
    assert view |> element("#last-good-read") |> render() =~ ~r/\d{4}-\d\d-\d\d \d\d:\d\d/
  end

  test "K2-AC1 a badge shows the state", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/tickets")

    assert has_element?(
             view,
             "#ticket-example-repo-1 [data-state-badge].rounded-full",
             "Ready for you to test"
           )
  end

  test "K2-AC2 the breadcrumb goes back to the list", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/tickets/example/repo/1")

    view |> element("nav[aria-label=breadcrumb] a", "Tickets") |> render_click()
    assert_redirect(view, ~p"/tickets")
  end

  test "K2-AC3 K27-AC1 an alert shows that a ticket does not exist", %{conn: conn} do
    {:ok, view, _html} =
      conn |> live(~p"/tickets/example/repo/999") |> follow_redirect(conn, ~p"/tickets")

    assert has_element?(view, "#flash-error [role=alert][data-part=root]", "Ticket not found")

    assert has_element?(view, "#flash-error .lucide-circle-exclamation-point")

    # The alert adds left padding to each element after its icon. That padding hid Close.
    refute has_element?(view, "#flash-error [role=alert] > span ~ button")
    view |> element("#flash-error button[aria-label=Close]") |> render_click()
    refute has_element?(view, "#flash-error")
  end

  test "K3-AC5 K3-AC6 the list and the ticket show the wait and the local work", %{conn: conn} do
    work = %{
      "1" => [
        %{
          "branch" => "feat/GH-1-example",
          "folder" => ".worktrees/GH-1-example",
          "commits" => 2,
          "changes" => 3
        }
      ]
    }

    :ok =
      Koba.Workspace.observe(
        fn ->
          %{repositories: [], tickets: %{"example/repo" => %{"work" => work, "named" => %{}}}}
        end,
        fn ->
          {:ok, []}
        end
      )

    {:ok, view, _html} = live(conn, ~p"/tickets")
    assert has_element?(view, "#ticket-example-repo-1 [data-wait=person] .lucide-user")
    assert has_element?(view, "#ticket-example-repo-1 [data-wait=person]", "person")
    assert has_element?(view, "#ticket-example-repo-1 [data-column=local]", "2 commits")
    assert has_element?(view, "#ticket-example-repo-1 [data-column=local]", "3 changes")

    {:ok, _view, html} = live(conn, ~p"/tickets/example/repo/1")
    assert html =~ ".worktrees/GH-1-example"
    assert html =~ "feat/GH-1-example"
  end

  test "K4-AC2 K4-AC3 the list and the ticket show the step", %{conn: conn} do
    work = %{
      "2" => [%{"branch" => "feat/GH-2-x", "folder" => nil, "commits" => 1, "changes" => 0}]
    }

    :ok =
      Koba.Workspace.observe(
        fn ->
          %{
            repositories: [],
            tickets: %{"example/repo" => %{"work" => work, "named" => %{"1" => "main"}}}
          }
        end,
        fn -> {:ok, []} end
      )

    {:ok, view, _html} = live(conn, ~p"/tickets")
    assert has_element?(view, "#ticket-example-repo-1 [data-step='13']", "13/20")
    assert has_element?(view, "#ticket-example-repo-1 [role=progressbar][aria-valuenow='65']")
    assert has_element?(view, "#ticket-example-repo-2 [data-step='8']", "8/20")

    {:ok, view, html} = live(conn, ~p"/tickets/example/repo/2")
    assert has_element?(view, "#steps li[aria-current=step]", "Committed on a branch")
    assert html =~ "Published and reported"
    assert html =~ "1 commit"
  end

  test "K39-AC1 K39-AC3 K39-AC4 a pull request gives the state and the step", %{conn: conn} do
    pull = %{
      "number" => 5,
      "title" => "Synthetic change",
      "url" => "https://example.test/pull/5",
      "draft" => false,
      "branch" => "fix/GH-2",
      "base" => "main",
      "updated_at" => DateTime.to_iso8601(DateTime.utc_now()),
      "merged_at" => nil,
      "conflict" => false,
      "review" => "APPROVED",
      "checks" => "FAILURE",
      "closes" => []
    }

    {:ok, list, _html} = live(conn, ~p"/tickets")
    row = "#ticket-example-repo-2"
    Koba.Pulls.observe(["example/repo"], fn _, _ -> {:ok, [pull]} end)
    assert has_element?(list, row <> " [data-state-badge]", "Running tests")
    assert has_element?(list, row <> " [data-step='10']", "Review")
    assert has_element?(list, row <> " [data-column=pulls]", "failed check")
    assert has_element?(list, row <> " [data-column=pulls] [data-signs]", "approved")
    # The comment of this one waits for the owner.
    assert has_element?(
             list,
             "#ticket-example-repo-1 [data-state-badge]",
             "Ready for you to test"
           )

    {:ok, view, html} = live(conn, ~p"/tickets/example/repo/2")
    assert html =~ "work_evidence"
    assert html =~ "example/repo #5 (failed check, approved) is ready for review"
    assert has_element?(view, "[data-state-badge]", "Running tests")
    assert has_element?(view, ~s([data-pull="example/repo#5"] [data-signs]), "approved")
    assert has_element?(view, "#steps li[aria-current=step]", "Review")

    # It is no draft and no evidence any more: the next read does not have it.
    Koba.Pulls.observe(["example/repo"], fn _, _ -> {:ok, []} end)

    assert has_element?(
             list,
             row <> " [data-state-badge][data-evidence-state=unknown]",
             "In Progress"
           )

    refute has_element?(list, row <> " [data-state-badge]", "Running tests")
  end

  test "worktrees with nothing new share one line", %{conn: conn} do
    clean = %{"branch" => "x", "folder" => "x", "commits" => 0, "changes" => 0}
    work = %{"1" => [clean, clean, %{clean | "commits" => 2}]}

    :ok =
      Koba.Workspace.observe(
        fn ->
          %{repositories: [], tickets: %{"example/repo" => %{"work" => work, "named" => %{}}}}
        end,
        fn -> {:ok, []} end
      )

    {:ok, view, _html} = live(conn, ~p"/tickets")
    assert has_element?(view, "#ticket-example-repo-1 [data-column=local]", "2 commits")

    assert has_element?(
             view,
             "#ticket-example-repo-1 [data-column=local]",
             "2 worktrees, nothing new"
           )
  end

  test "K5-AC1 K5-AC3 K5-AC5 K27-AC1 the leftovers are below the open tickets", %{conn: conn} do
    item = %{
      "repository" => "example/repo",
      "number" => 9,
      "branch" => "feat/GH-9-x",
      "folder" => ".worktrees/GH-9-x",
      "commits" => 0,
      "changes" => 0,
      "in_use" => false,
      "kb" => 3_145_728,
      "build_kb" => 1_048_576
    }

    closed = [
      %{
        "repository" => "example/repo",
        "number" => 9,
        "title" => "Old",
        "url" => "https://example.test/9",
        "closed_at" => "2026-12-20T10:00:00Z"
      },
      %{
        "repository" => "example/repo",
        "number" => 8,
        "title" => "Older",
        "url" => "https://example.test/8",
        "closed_at" => "2026-12-19T10:00:00Z"
      }
    ]

    shared = [%{"name" => "Dart packages", "path" => "~/.pub-cache", "kb" => 2_097_152}]
    items = [item, %{item | "number" => 8, "changes" => 2}]
    :ok = Koba.Cleanup.observe(fn -> %{items: items, shared: shared} end, fn -> {:ok, closed} end)

    {:ok, view, html} = live(conn, ~p"/tickets")
    assert has_element?(view, "#done-example-repo-9 [data-verdict=safe]", "safe to clean")
    assert has_element?(view, "#done-example-repo-9", "3.0 GB")
    assert has_element?(view, "#done-example-repo-9", ".worktrees/GH-9-x")
    assert has_element?(view, "#done-example-repo-8 [data-verdict=check]", "check first")

    assert has_element?(
             view,
             "#done-example-repo-8 [data-verdict=check] .lucide-triangle-exclamation-point"
           )

    assert has_element?(view, "#done-example-repo-8", "2 changed files")
    assert has_element?(view, "#shared", "Dart packages")
    assert has_element?(view, "#shared", "2.0 GB")

    {open, _} = :binary.match(html, "All open tickets")
    {done, _} = :binary.match(html, "still on this computer")
    assert open < done
  end

  # The tracker has these tickets, and Koba read them before the last minute.
  defp poller!(issues) do
    Koba.ApiFixture.tracker!(issues)
    poller = start_supervised!(Koba.Observer.Poller)
    _ = :sys.get_state(poller)
    assert_received {:tracker, _}
    earlier!()
    poller
  end

  defp earlier! do
    Koba.Repo.update_all(from(r in Koba.Tasks.Run, where: r.task_id == "read-tickets"),
      set: [finished_at: DateTime.add(DateTime.utc_now(:second), -61)]
    )
  end

  test "K31-AC19 Read now shows a new ticket without a reload", %{conn: conn} do
    first = Koba.ApiFixture.issue(1)
    poller = poller!([first])
    {:ok, view, _} = live(conn, ~p"/tickets")
    refute has_element?(view, "#ticket-example-repo-9")

    Koba.ApiFixture.tracker!([first, Koba.ApiFixture.issue(9)])
    view |> element("#read-now", "Read now") |> render_click()
    _ = :sys.get_state(poller)
    assert has_element?(view, "#ticket-example-repo-9")
    assert_received {:tracker, "example/repo"}
  end

  test "K31-AC20 two pages make one read, and both say when the next one can start", %{
    conn: conn
  } do
    poller = poller!([])
    pages = for _ <- 1..2, do: conn |> live(~p"/tickets") |> elem(1)

    # Both clicks come before the read starts.
    :ok = :sys.suspend(poller)
    for page <- pages, do: page |> element("#read-now") |> render_click()
    :ok = :sys.resume(poller)
    _ = :sys.get_state(poller)
    assert_received {:tracker, _}
    refute_received {:tracker, _}

    for page <- pages do
      assert has_element?(page, "#read-now[disabled]")
      assert has_element?(page, "#read-rest", ~r/can start at \d\d:\d\d:\d\d UTC/)
      # A click of an old page, or of a script.
      assert render_click(page, "read_now") =~ "can start at"
    end

    _ = :sys.get_state(poller)
    refute_received {:tracker, _}

    # A page that opens now says the same.
    {:ok, new, _} = live(conn, ~p"/tickets")
    assert has_element?(new, "#read-now[disabled]")

    earlier!()

    for page <- [new | pages] do
      send(page.pid, :read_rest)
      refute has_element?(page, "#read-now[disabled]")
      refute has_element?(page, "#read-rest")
    end

    new |> element("#read-now") |> render_click()
    _ = :sys.get_state(poller)
    assert_received {:tracker, _}
  end

  test "K31-AC20 the button comes back by itself, and other tasks change nothing", %{conn: conn} do
    poller!([])

    Koba.Repo.update_all(from(r in Koba.Tasks.Run, where: r.task_id == "read-tickets"),
      set: [finished_at: DateTime.add(DateTime.utc_now(:second), -58)]
    )

    {:ok, view, _} = live(conn, ~p"/tickets")
    assert has_element?(view, "#read-now[disabled]")
    Koba.Tasks.broadcast("read-pulls")
    Koba.Tasks.broadcast(1)
    assert has_element?(view, "#read-now[disabled]")
    Koba.AgentFixture.wait_until(fn -> not has_element?(view, "#read-now[disabled]") end)
  end

  test "K31-AC19 Read now without the reads of Koba", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/tickets")
    assert view |> element("#read-now") |> render_click() =~ "The reads of Koba are not on"
  end
end
