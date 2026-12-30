defmodule KobaWeb.TicketStateLiveTest do
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Koba.{Cleanup, Observer, Repo, Work}
  alias Koba.Tickets.Issue
  alias Koba.Work.{Question, Run}

  @page "/tickets/example/repo/1"
  @now ~U[2026-12-26 10:00:00Z]

  setup do
    start_supervised!(Koba.Jido)
    observe([issue(1), issue(2)])
    :ok
  end

  defp issue(number, fields \\ []) do
    struct!(
      %Issue{
        number: number,
        title: "Synthetic #{number}",
        url: "https://example.test/issues/#{number}",
        created_at: ~U[2026-12-14 08:00:00Z],
        board_status: "In Progress",
        comments: [
          %{
            body: "The owner must decide: CSV or JSON?",
            url: "https://example.test/issues/#{number}#c1",
            created_at: ~U[2026-12-15 08:00:00Z]
          }
        ]
      },
      fields
    )
  end

  defp observe(issues),
    do: :ok = Observer.observe("example/repo", fn _ -> {:ok, %{issues: issues, tags: []}} end)

  defp close(numbers) do
    closed =
      for number <- numbers,
          do: %{
            "repository" => "Example/repo",
            "number" => number,
            "title" => "Synthetic",
            "url" => "https://example.test/issues/#{number}",
            "closed_at" => "2026-12-25T10:00:00Z"
          }

    :ok = Cleanup.observe(fn -> %{items: [], shared: []} end, fn -> {:ok, closed} end)
  end

  defp agent(fields) do
    Repo.insert!(
      struct!(
        %Run{
          id: Ecto.UUID.generate(),
          repository: "example/repo",
          number: "1",
          title: "Synthetic 1",
          place: "headless",
          clone: "repo",
          folder: ".worktrees/GH-1-synthetic",
          branch: "fix/GH-1-synthetic",
          state: "working",
          step: 7,
          started_at: @now,
          changed_at: @now
        },
        fields
      )
    )
  end

  defp ask(run) do
    Repo.insert!(%Question{
      run_id: run.id,
      repository: run.repository,
      number: run.number,
      step: run.step,
      line: 1,
      position: 1,
      parts: Koba.AgentFixture.question(),
      state: "open",
      asked_at: @now
    })
  end

  test "K1-AC9 the agent decides the badge, Waiting for you, and Home at once", %{conn: conn} do
    {:ok, ticket, _} = live(conn, @page)
    {:ok, list, _} = live(conn, ~p"/tickets")
    {:ok, home, _} = live(conn, ~p"/")
    assert has_element?(ticket, "[data-state-badge]", "Needs your answer")
    assert has_element?(list, "#waiting-for-you", "Synthetic 1")
    assert has_element?(home, "#home-example-repo", "2 for you")

    run = agent([])
    Work.broadcast()
    assert has_element?(ticket, "[data-state-badge]", "Building")
    assert has_element?(list, "#ticket-example-repo-1 [data-state-badge]", "Building")
    assert has_element?(list, "#ticket-example-repo-1 [data-wait=agent]")
    refute has_element?(list, "#waiting-for-you", "Synthetic 1")
    assert has_element?(list, "#waiting-for-you", "Synthetic 2")
    refute has_element?(home, "#waiting-for-you", "Synthetic 1")
    assert has_element?(home, "#home-example-repo", "1 for you")

    ask(run)
    Work.update(run, state: "waits")
    assert has_element?(ticket, "[data-state-badge]", "Needs your answer")
    assert has_element?(list, "#ticket-example-repo-1 [data-state-badge]", "Needs your answer")
    assert has_element?(list, "#waiting-for-you", "Which format does the export use?")
    assert has_element?(home, "#home-example-repo", "2 for you")
  end

  describe "a ticket that is ready for the owner to test (#75)" do
    defp to_test(waits_on) do
      comment = %{
        body: "**Blocked, 2026-12-23. Waits on: #{waits_on}.**",
        url: "https://example.test/issues/1#c2",
        created_at: ~U[2026-12-23 08:00:00Z]
      }

      observe([issue(1, board_status: "Manual testing", comments: [comment])])
    end

    test "says which steps of the test are missing", %{conn: conn} do
      to_test("the owner, the passkey sign-in")
      {:ok, view, _} = live(conn, @page)

      assert has_element?(view, "#owner-test-steps", "the owner, the passkey sign-in")
      assert has_element?(view, "#owner-test-absent", "the device or the version")
    end

    test "says nothing more when the text names the device and the version", %{conn: conn} do
      to_test("the owner, the passkey sign-in on a phone with mobile 0.8.2")
      {:ok, view, _} = live(conn, @page)

      assert has_element?(view, "#owner-test-steps", "on a phone with mobile 0.8.2")
      refute has_element?(view, "#owner-test-absent")
      refute has_element?(view, "#owner-test-missing")
    end

    test "does not have Start an agent as the first button", %{conn: conn} do
      to_test("the owner, the passkey sign-in")
      {:ok, view, _} = live(%{conn | host: "localhost"}, @page)

      assert has_element?(view, "#ticket-actions > a:first-child", "Open the issue")
      assert has_element?(view, "#ticket-actions > a + button", "Start an agent")
    end

    test "is not the state when the wait line says not the owner", %{conn: conn} do
      comment = %{
        body:
          "**Blocked, 2026-12-23. Waits on: the automated acceptance run of #2, not the owner.**",
        url: "https://example.test/issues/1#c2",
        created_at: ~U[2026-12-23 08:00:00Z]
      }

      observe([issue(1, board_status: "In QA", comments: [comment])])
      {:ok, view, _} = live(conn, @page)

      assert has_element?(view, "[data-state-badge]", "Checking the release")
      refute has_element?(view, "#owner-test")
    end
  end

  test "the page says what is not proven, and the limit of the proof (#40)",
       %{conn: conn} = context do
    %{tmp_dir: root} = Koba.FolderFixture.folder(context)
    File.mkdir_p!(Path.join(root, "tmp/test-results"))

    report = %{
      proven: 1,
      criteria: 2,
      other_content: false,
      list: [
        %{id: "K1-AC1", title: "The first one", spec: "docs/specs/k1.md", result: "test"},
        %{id: "K1-AC2", title: "The second one", spec: "docs/specs/k1.md", result: "missing"}
      ]
    }

    File.write!(Path.join(root, "tmp/test-results/specs.json"), Jason.encode!(report))
    agent(clone: root, folder: ".", state: "stopped")

    {:ok, view, _} = live(conn, @page)
    assert has_element?(view, "#spec-proof-count", "1 of 2 criteria of the specs have proof")
    assert has_element?(view, "#spec-proof-open [data-not-proven=K1-AC2]", "The second one")
    refute has_element?(view, "#spec-proof-open [data-not-proven=K1-AC1]")

    assert has_element?(
             view,
             "#spec-proof-note",
             "Passing tests prove the written criteria. They do not prove that the software has no faults."
           )

    refute render(view) =~ "ertified"
  end

  test "K39-AC8 K39-AC9 Waiting for you has mine first, and each ticket one time", %{conn: conn} do
    mine = [assigned: :me, priority: 2]
    observe([issue(1, assigned: :other), issue(2, mine), issue(3, assigned: :nobody)])

    # A ticket of Linear with work in two repositories.
    for name <- ~w(shop server) do
      both = issue("EX-12", assigned: :me, priority: 1)
      read = fn _ -> {:ok, %{issues: [both], tags: []}} end
      :ok = Observer.observe("example-org/#{name}", read)
    end

    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#waiting-for-you", "Waiting for you (4)")

    lines =
      view
      |> element("#waiting-for-you")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[data-waiting]")
      |> LazyHTML.attribute("data-waiting")

    assert lines == ~w(EX-12 2 3 1)

    line = "#waiting-for-you [data-waiting=EX-12]"
    assert has_element?(view, line, "example-org/server")
    assert has_element?(view, line, "example-org/shop")
    assert has_element?(view, line, "Assigned to you")
    assert has_element?(view, line, "Urgent")
    assert has_element?(view, "#waiting-for-you [data-waiting='2']", "High")
    assert has_element?(view, "#waiting-for-you [data-waiting='3']", "No assignee")

    assert has_element?(
             view,
             "#waiting-for-you [data-waiting='1']",
             "Assigned to another account"
           )
  end

  test "K1-AC10 a closed issue is done, also when its agent stopped at step 11", %{conn: conn} do
    agent(state: "waits", step: 11)
    observe([issue(2)])
    close([1])

    {:ok, view, _} = live(conn, @page)
    assert has_element?(view, "[data-state-badge]", "Done")
    assert has_element?(view, "#steps li[aria-current=step]", "Published and reported")
  end

  test "K39-AC7 a closed ticket with an open pull request gives a warning", %{conn: conn} do
    pull = %{
      "number" => 5,
      "title" => "Synthetic change",
      "url" => "https://example.test/pull/5",
      "draft" => false,
      "branch" => "fix/GH-1",
      "base" => "main",
      "updated_at" => DateTime.to_iso8601(DateTime.utc_now()),
      "merged_at" => nil,
      "conflict" => false,
      "review" => nil,
      "checks" => nil,
      "closes" => []
    }

    {:ok, list, _} = live(conn, ~p"/tickets")
    {:ok, home, _} = live(conn, ~p"/")
    Koba.Pulls.observe(["example/repo"], fn _, _ -> {:ok, [pull]} end)
    refute has_element?(list, "#closed-with-pulls")
    {:ok, ticket, _} = live(conn, @page)
    refute has_element?(ticket, "#closed-with-pulls")

    observe([issue(2)])
    close([1])

    for view <- [list, home] do
      assert has_element?(view, "#closed-with-pulls", "#1 Synthetic")
      assert has_element?(view, ~s(#closed-with-pulls a[href="https://example.test/pull/5"]))
    end

    {:ok, ticket, _} = live(conn, @page)
    assert has_element?(ticket, "#closed-with-pulls", "open")
    assert has_element?(ticket, ~s(#closed-with-pulls a[href="https://example.test/pull/5"]))

    observe([issue(1), issue(2)])
    refute has_element?(list, "#closed-with-pulls")
    refute has_element?(home, "#closed-with-pulls")
  end

  test "K1-AC10 an issue that is Done on the board is done", %{conn: conn} do
    agent(state: "waits", step: 11)
    observe([issue(1, board_status: "Done"), issue(2)])

    {:ok, view, _} = live(conn, @page)
    assert has_element?(view, "[data-state-badge]", "Done")

    {:ok, view, _} = live(conn, ~p"/tickets")
    assert has_element?(view, "#ticket-example-repo-1 [data-state-badge]", "Done")
    assert has_element?(view, "#ticket-example-repo-1 [data-step='20']")
    refute has_element?(view, "#waiting-for-you", "Synthetic 1")
    # The tickets that still need work are first.
    assert has_element?(view, "#ticket-example-repo-2 + #ticket-example-repo-1")
  end

  test "K1-AC11 an issue that is open again is not done", %{conn: conn} do
    close([1])
    {:ok, view, _} = live(conn, @page)
    assert has_element?(view, "[data-state-badge]", "Needs your answer")
  end

  test "K55-AC9 a sentence about a feature is not a question", %{conn: conn} do
    # The text of #38, where the words "open" and "owner" gave "waiting answer".
    stored = "test/support/stored_runs.json" |> File.read!() |> Jason.decode!()
    %{"title" => title, "body" => body} = stored["38"]["ticket"]
    observe([issue(1, title: title, body: body, comments: [])])

    {:ok, page, _} = live(conn, @page)
    {:ok, tickets, _} = live(conn, "/tickets?cycle=all")
    {:ok, home, _} = live(conn, "/")
    assert has_element?(page, "[data-state-badge]")
    assert has_element?(tickets, "#ticket-example-repo-1 [data-state-badge]")

    for view <- [page, tickets, home],
        do: refute(has_element?(view, "[data-state-badge]", "waiting"))
  end
end
