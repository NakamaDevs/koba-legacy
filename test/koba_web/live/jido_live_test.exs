defmodule KobaWeb.JidoLiveTest do
  # Not async: the memory of the failures has one name.
  use KobaWeb.ConnCase, async: false

  import Koba.JidoFixture
  import Phoenix.LiveViewTest

  alias Koba.Tickets.Activity

  @moduletag :capture_log

  defp fail(number, kind, fields \\ %{}) do
    failure = %{repository: "example/repo", number: number, kind: kind, type: :timeout, code: nil}
    Activity.failed(Map.merge(failure, fields))
  end

  defp open(conn) do
    {:ok, view, _html} = live(conn, "/jido")
    view
  end

  defp value(view, id), do: view |> element("##{id}") |> render() |> text()
  defp text(html), do: html |> LazyHTML.from_fragment() |> LazyHTML.text() |> String.trim()

  defp agents(view) do
    html = view |> render() |> LazyHTML.from_fragment()
    for link <- LazyHTML.query(html, "#failures > li a.font-medium"), do: text_of(link)
  end

  defp text_of(link), do: link |> LazyHTML.text() |> String.trim()

  test "K45-AC8 the menu has the page, and the page has the way to Studio", %{conn: conn} do
    start_supervised!(Activity)
    view = open(conn)
    assert has_element?(view, "nav a[href='/jido']", "Jido")
    # A full load: without the mark of a move inside LiveView.
    assert has_element?(view, "#open-studio[href='/studio']:not([data-phx-link])", "Open Jido")
    assert has_element?(view, "#no-failures")
  end

  test "the page has the notifications button, and the button opens the panel", %{conn: conn} do
    start_supervised!(Activity)
    view = open(conn)
    view |> element("#notices-button") |> render_click()
    assert has_element?(view, "#notices-panel")
  end

  test "K45-AC2 K45-AC3 each failure has its agent, time, reason, and turn", %{conn: conn} do
    start_supervised!(Activity)

    reasons = [
      not_started: "Koba could not start the agent of this ticket.",
      refused: "Jido refused the data of the ticket.",
      database: "The database did not accept the save.",
      no_answer: "The agent did not answer in 40 seconds.",
      late: "The agent did not answer in time.",
      other: "The turn failed for another reason. The log has the error."
    ]

    for {kind, _text} <- reasons, do: fail(7, kind)
    fail(8, :other, %{type: :internal, code: :agent_turn_timeout, turn_id: "turn-1"})
    _ = activity()
    view = open(conn)

    for {kind, text} <- reasons,
        do: assert(has_element?(view, "#failures > li[data-kind=#{kind}] p", text))

    [%{at: at} | _] = activity().failures
    row = "#failures > li:first-child"
    assert has_element?(view, "#{row} a[href='/tickets/example/repo/8']", "example/repo#8")
    assert has_element?(view, "#{row} time[datetime='#{DateTime.to_iso8601(at)}']")
    assert has_element?(view, row, "agent_turn_timeout")
    path = "/studio/agents/example%2Frepo%238/turns?turn=turn-1"
    assert has_element?(view, "#{row} a[href='#{path}']:not([data-phx-link])")
    refute has_element?(view, "li[data-kind=database] a", "Open the turn")
    refute has_element?(view, "#no-failures")
  end

  test "K45-AC3 the page says 40 seconds only for a wait of 40 seconds", %{conn: conn} do
    start!()
    assert :ok = save(1)
    pid = Jido.whereis_agent(Koba.Jido, "example/repo#1")
    :sys.suspend(pid)

    # The wait of Koba is 40 seconds here, but Jido stops after 5 seconds, because it cannot find the agent.
    {microseconds, answer} = :timer.tc(fn -> save(1) end)
    :sys.resume(pid)
    assert answer == {:error, :timeout}
    assert microseconds < 40_000_000
    assert [%{kind: :late, type: :timeout}] = activity().failures

    view = open(conn)
    assert has_element?(view, "#failures > li p", "The agent did not answer in time.")
    refute has_element?(view, "#failures > li p", "40 seconds")
  end

  test "K45-AC4 the private text of an error is not on the page", %{conn: conn} do
    start!()
    assert :ok = save(1)
    refuse!("UPDATE")
    assert {:error, _} = save(1)
    _ = activity()
    view = open(conn)
    assert has_element?(view, "#failures > li[data-kind=database]")
    for text <- private(), do: refute(render(view) =~ text)
  end

  test "K45-AC9 K45-AC10 the numbers of the turns and of the saves", %{conn: conn} do
    start!()
    view = open(conn)
    assert :ok = save(1)
    assert :ok = save(2)
    refuse!("UPDATE")
    assert {:error, _} = save(1)
    page = eventually(fn -> if activity().turns.count == 3, do: activity() end)
    _ = :sys.get_state(view.pid)

    assert value(view, "turns-count") == "3"
    assert value(view, "turns-failures") == "1"

    for {id, numbers} <- [turns: page.turns, saves: page.saves] do
      assert value(view, "#{id}-average") ==
               :io_lib.format("~.1f ms", [numbers.average]) |> to_string()

      assert value(view, "#{id}-longest") ==
               :io_lib.format("~.1f ms", [numbers.longest]) |> to_string()
    end

    assert value(view, "saves-count") == "#{page.saves.count}"
    assert value(view, "saves-failures") == "#{page.saves.failures}"
    assert value(view, "already-there") == "1"
  end

  test "K45-AC11 the page has the limit of the setting", %{conn: conn} do
    start_supervised!(Activity)
    assert conn |> open() |> has_element?("#idle-limit", "1 hour")

    before = Application.fetch_env!(:koba, Koba.Jido)
    on_exit(fn -> Application.put_env(:koba, Koba.Jido, before) end)
    minutes = [activation: [idle_residency_timeout: :timer.minutes(5)]]
    Application.put_env(:koba, Koba.Jido, minutes)
    assert conn |> open() |> has_element?("#idle-limit", "5 minutes")
  end

  test "K45-AC13 the newest 100 failures, and a new one without a reload", %{conn: conn} do
    start_supervised!(Activity)
    for number <- 1..101, do: fail(number, :other)
    _ = activity()
    view = open(conn)
    assert agents(view) == for(number <- 101..2//-1, do: "example/repo##{number}")

    fail(102, :other)
    _ = activity()
    assert ["example/repo#102", "example/repo#101" | _] = shown = agents(view)
    assert length(shown) == 100
    assert List.last(shown) == "example/repo#3"
  end
end
