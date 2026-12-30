defmodule KobaWeb.CycleLiveTest do
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Koba.Observer
  alias Koba.Tickets.Issue

  setup do
    start_supervised!(Koba.Jido)

    observe("example/one", [
      issue(1, "Todo", cycle: status(true), priority: 3),
      issue(2, "In review", cycle: status(true), priority: 2, due: "2027-01-09"),
      issue(3, "Todo", cycle: status(true), priority: 2, due: "2027-01-02"),
      issue(4, "Todo", cycle: status(false), priority: 1),
      issue(5, "Awaiting decision", cycle: status(false)),
      issue(6, "Manual testing", cycle: status(false))
    ])

    cycle = %{
      "source" => "cycle",
      "name" => "Cycle 12",
      "start" => "2026-12-22",
      "end" => "2027-01-05",
      "current" => true,
      "own" => "Cycle 12"
    }

    observe("example/two", [
      issue("APP-1", "Todo", cycle: cycle, due: "2026-12-30"),
      issue("APP-2", "Todo", cycle: %{cycle | "current" => false, "own" => "Cycle 13"})
    ])

    observe("example/three", [
      issue(1, "Todo", cycle: %{"source" => nil, "why" => "no_board"}),
      issue(2, "Manual testing", cycle: %{"source" => nil, "why" => "no_board"})
    ])

    :ok
  end

  defp status(current), do: %{"source" => "status", "current" => current}

  defp issue(number, status, fields) do
    struct!(
      %Issue{
        number: number,
        title: "Synthetic #{number}",
        url: "https://example.test/issues/#{inspect(fields[:cycle]["source"])}/#{number}",
        created_at: ~U[2026-12-14 08:00:00Z],
        board_status: status
      },
      fields
    )
  end

  defp observe(name, issues),
    do: :ok = Observer.observe(name, fn _ -> {:ok, %{issues: issues, tags: []}} end)

  defp rows(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("[id^=ticket-example]")
    |> LazyHTML.attribute("id")
    |> Enum.map(&String.replace_prefix(&1, "ticket-example-", ""))
  end

  test "K47-AC3 K47-AC4 K47-AC6 Tickets shows the cycle first, and the address keeps the choice",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/tickets")
    refute has_element?(view, "#ticket-example-one-4")
    refute has_element?(view, "#ticket-example-two-APP-2")
    assert has_element?(view, "#ticket-example-three-1")
    assert has_element?(view, "#cycle-filter [aria-current=true]", "Current cycle")
    assert has_element?(view, "#cycle-hidden", "3 tickets")
    assert has_element?(view, "#cycle-sources", "column Status")
    assert has_element?(view, "#cycle-sources", "Cycle 12")
    assert has_element?(view, "#cycle-sources", "no project board")

    {:ok, view, _html} = live(conn, ~p"/tickets?repos=example/one")
    assert rows(view) == ~w(one-3 one-2 one-1 one-5)
    assert has_element?(view, "#ticket-example-one-3", "High")
    assert has_element?(view, "#ticket-example-one-3 [data-due]", "2027-01-02")
    assert has_element?(view, "#ticket-example-one-3 [data-cycle=in]", "Current cycle")
    assert has_element?(view, "#ticket-example-one-5 [data-cycle=out]", "waits for your answer")

    view |> element("#cycle-filter a", "All open") |> render_click()
    path = assert_patch(view)
    assert rows(view) == ~w(one-4 one-3 one-2 one-1 one-5 one-6)

    {:ok, view, _html} = live(conn, path)
    assert rows(view) == ~w(one-4 one-3 one-2 one-1 one-5 one-6)
    refute has_element?(view, "#cycle-hidden")

    view |> element("#cycle-order a", "Date first") |> render_click()
    path = assert_patch(view)
    assert rows(view) == ~w(one-3 one-2 one-4 one-1 one-5 one-6)

    # The choice also stays with another repository.
    view |> element("#filter a", "example/two") |> render_click()
    assert assert_patch(view) != path
    assert Enum.take(rows(view), 2) == ~w(two-APP-1 one-3)
  end

  test "K53-AC4 the page says that the cycle is not known, and not that there is none", %{
    conn: conn
  } do
    refused = %{"source" => nil, "why" => "no_access"}

    observe("example/refused", [
      issue(1, nil, cycle: refused),
      issue(2, "Todo", cycle: status(true))
    ])

    {:ok, view, _html} = live(conn, ~p"/tickets?repos=example/refused")
    assert rows(view) |> Enum.sort() == ~w(refused-1 refused-2)
    assert has_element?(view, "#cycle-sources", "The cycle is not known")
    refute has_element?(view, "#cycle-sources", "No cycle")

    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#home-example-refused", "Cycle not known")
  end

  test "K47-AC5 K47-AC7 Home has one line for each project, and nothing important disappears",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    one = "#home-example-one"
    assert has_element?(view, one, "column Status")
    assert has_element?(view, one, "4 of 6 open tickets")
    assert has_element?(view, one <> " [data-state=new]", "2 Not started")
    assert has_element?(view, one <> " [data-state=waiting_answer]", "1 Needs your answer")
    assert has_element?(view, one, "1 for you")
    assert has_element?(view, one, "1 more for you outside the cycle")
    assert has_element?(view, "#home-example-two", "Cycle 12 (2026-12-22 to 2027-01-05)")
    assert has_element?(view, "#home-example-three", "No cycle")
    assert has_element?(view, "#home-example-three", "2 open tickets")

    assert has_element?(view, "#waiting-for-you [data-waiting='5']", "waits for your answer")
    refute has_element?(view, "#waiting-for-you [data-waiting='6']")

    view |> element("#cycle-filter a", "All open") |> render_click()
    path = assert_patch(view)
    assert has_element?(view, "#waiting-for-you [data-waiting='6']")
    {:ok, view, _html} = live(conn, path)
    assert has_element?(view, "#waiting-for-you [data-waiting='6']")
    assert has_element?(view, one <> " a[href*='cycle=all']")
  end
end
