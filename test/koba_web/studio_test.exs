defmodule KobaWeb.StudioTest do
  # Not async: the agents use a shared connection.
  use KobaWeb.ConnCase, async: false

  import Koba.JidoFixture
  import Phoenix.LiveViewTest

  alias Koba.Tickets.Store

  @moduletag :capture_log

  @agent "/studio/agents/example%2Frepo%231"

  defp open(conn, path) do
    {:ok, view, _html} = live(conn, path)
    render_async(view, 10_000)
    view
  end

  test "K45-AC1 the agent of a new ticket, its state, and its good turn", %{conn: conn} do
    start!()
    assert :ok = save(1)

    view = open(conn, "/studio/agents")
    assert has_element?(view, "#studio-agent-rows a[href='#{@agent}']", "example/repo#1")

    view = open(conn, @agent)
    assert has_element?(view, "#studio-agent-status", "Work state")
    assert has_element?(view, "#studio-agent-status", "Idle")
    assert has_element?(view, "#studio-agent-snapshot", "koba_ticket")

    view = open(conn, @agent <> "/turns")
    assert has_element?(view, "#studio-turn-rows", "Committed")
    refute has_element?(view, "#studio-turn-rows", "Failed")
  end

  test "K45-AC2 the link of a failure opens its failed turn", %{conn: conn} do
    start!()
    assert :ok = save(1)
    # A text and not a map: Jido refuses it in the turn.
    assert {:error, {:not_committed, turn}} = Store.save("example/repo", 1, "no map")
    text = conn |> turn_from_link() |> element("#studio-history-turn") |> render()
    text = text |> LazyHTML.from_fragment() |> LazyHTML.text()
    assert text =~ turn.turn_id
    assert text =~ ~r/Outcome\s*Failed/
  end

  test "K45-AC4 the private text of an error is on no page of Studio", %{conn: conn} do
    start!()
    assert :ok = save(1)
    refuse!("UPDATE")
    assert {:error, reason} = save(1)
    assert inspect(reason, limit: :infinity, printable_limit: :infinity) =~ title()

    turn = conn |> turn_from_link() |> render()
    others = for path <- [@agent, "/studio/agents", "/studio"], do: conn |> open(path) |> render()
    for page <- [turn | others], text <- private(), do: refute(page =~ text)
  end

  # The page that the link of the newest failure opens. Studio gets the end of the turn after the caller.
  defp turn_from_link(conn) do
    _ = activity()
    {:ok, page, _html} = live(conn, "/jido")
    link = page |> element("#failures a", "Open the turn in Studio") |> render()
    [path] = link |> LazyHTML.from_fragment() |> LazyHTML.attribute("href")

    eventually(fn ->
      view = open(conn, path)
      if has_element?(view, "#studio-history-turn"), do: view
    end)
  end

  test "K45-AC5 Studio only reads", %{conn: conn} do
    start!()
    assert :ok = save(1)

    revision = fn ->
      pid = Jido.whereis_agent(Koba.Jido, "example/repo#1")
      snapshot = Jido.AgentServer.snapshot(pid)
      {snapshot.agent_revision, snapshot.persistence_revision}
    end

    before = revision.()
    view = open(conn, @agent)
    refute has_element?(view, "[phx-click=send_signal]")
    refute has_element?(view, "#studio-agent-signal-actions")

    for type <- ["ticket.observed", "koba.ticket.observed"],
        do: render_hook(view, "send_signal", %{"type" => type})

    render_async(view, 10_000)
    assert revision.() == before
    refute has_element?(view, "#studio-agent-turn")
    assert %{turns: %{count: 1}} = activity()

    assert conn |> get("/studio/components") |> response(404)
  end
end
