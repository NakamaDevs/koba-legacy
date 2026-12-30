defmodule KobaWeb.ComputerFilterLiveTest do
  @moduledoc "The name of the computer on each row, and the filter for one computer (#111)."
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Koba.{Observer, Repo}
  alias Koba.Tickets.Issue
  alias Koba.Work.{Computer, Run}

  @now ~U[2026-12-26 10:00:00Z]

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)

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

    here = run!("1", nil, "headless")
    other = run!("2", "studio", "rex")
    %{conn: %{conn | host: "localhost"}, here: here, other: other}
  end

  # A run that ended, so that no program of Koba works on it.
  defp run!(number, server, place) do
    Repo.insert!(%Run{
      id: Ecto.UUID.generate(),
      repository: "example/repo",
      number: number,
      title: "Synthetic #{number}",
      place: place,
      server: server,
      mode: "steps",
      clone: "repo",
      folder: ".worktrees/GH-#{number}-synthetic",
      branch: "feat/GH-#{number}-synthetic",
      state: "stopped",
      started_at: @now,
      changed_at: @now,
      finished_at: @now
    })
  end

  defp select(view, name),
    do: view |> form("#computer-filter", computer: name) |> render_change()

  test "the rule names the computer of a run", %{here: here, other: other} do
    assert Computer.name(here) == "This computer"
    assert Computer.name(other) == "studio"
    assert Computer.names() == ["This computer", "studio"]

    assert Computer.of(Computer.of_tickets(), %{repository: "Example/Repo", number: 2}) ==
             "studio"

    assert Computer.of(Computer.of_tickets(), %{repository: "example/repo", number: 3}) == nil
    assert Computer.selection("not a computer", Computer.names()) == nil
  end

  # A server starts no agent, so each of its runs came with the move of the history.
  test "on a server, a run without a Rex server is not on this computer", %{
    here: here,
    other: other
  } do
    Application.put_env(:koba, :server_mode, %{})
    on_exit(fn -> Application.delete_env(:koba, :server_mode) end)

    assert Computer.name(here) == "Another computer"
    assert Computer.name(other) == "studio"
    assert Computer.names() == ["Another computer", "studio"]
    assert Computer.of(Computer.of_tickets(), here) == "Another computer"
  end

  test "the address keeps the selection, so a reload keeps it", context do
    %{conn: conn, here: here, other: other} = context

    {:ok, view, _html} = live(conn, "/agents")
    select(view, "studio")
    assert_patch(view, "/agents?computer=studio")
    select(view, "")
    assert_patch(view, "/agents")

    {:ok, view, _html} = live(conn, "/agents?computer=studio")
    assert has_element?(view, "[data-run='#{other.id}']")
    refute has_element?(view, "[data-run='#{here.id}']")
    assert has_element?(view, "#computer-select option[selected][value='studio']")

    {:ok, view, _html} = live(conn, "/tickets?repos=example/repo")
    select(view, "studio")
    assert_patch(view, "/tickets?computer=studio&repos=example%2Frepo")

    {:ok, view, _html} = live(conn, "/tickets?computer=studio")
    assert has_element?(view, "#ticket-example-repo-2")
    refute has_element?(view, "#ticket-example-repo-1")

    {:ok, view, _html} = live(conn, "/sessions")
    select(view, "studio")
    assert_patch(view, "/sessions?computer=studio")

    {:ok, view, _html} = live(conn, "/sessions?computer=studio")
    assert has_element?(view, "#no-sessions-of-computer", "studio")
  end

  test "Queue & runs names the computer of each agent and shows only the selected one", context do
    %{conn: conn, here: here, other: other} = context
    {:ok, view, _html} = live(conn, "/agents")

    assert has_element?(view, "[data-run='#{here.id}'] [data-computer='This computer']")
    assert has_element?(view, "[data-run='#{other.id}'] [data-computer='studio']")

    select(view, "studio")
    assert has_element?(view, "[data-run='#{other.id}']")
    refute has_element?(view, "[data-run='#{here.id}']")
    assert has_element?(view, "#computer-select option[selected][value='studio']")

    select(view, "")
    assert has_element?(view, "[data-run='#{here.id}']")
  end

  test "Tickets names the computer of each ticket and shows only the selected one", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/tickets")

    assert has_element?(view, "#ticket-example-repo-1 [data-computer='This computer']")
    assert has_element?(view, "#ticket-example-repo-2 [data-computer='studio']")
    assert has_element?(view, "#ticket-example-repo-3")
    refute has_element?(view, "#ticket-example-repo-3 [data-computer]")

    select(view, "studio")
    assert has_element?(view, "#ticket-example-repo-2")
    refute has_element?(view, "#ticket-example-repo-1")
    refute has_element?(view, "#ticket-example-repo-3")
    assert has_element?(view, "#tickets", "with work on studio (1)")
  end

  test "Sessions has the filter, and says that another computer has no session here", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/sessions")

    assert has_element?(view, "#computer-select option[value='studio']")
    refute has_element?(view, "#no-sessions-of-computer")

    select(view, "studio")
    assert has_element?(view, "#no-sessions-of-computer", "studio")

    select(view, "This computer")
    refute has_element?(view, "#no-sessions-of-computer")
  end
end
