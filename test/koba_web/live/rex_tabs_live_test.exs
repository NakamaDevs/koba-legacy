defmodule KobaWeb.RexTabsLiveTest do
  @moduledoc "The buttons for the tab of a step. See `docs/specs/k38-open-the-tab-of-a-step.md`."
  use KobaWeb.ConnCase, async: false

  import Koba.AgentFixture
  import Koba.ApiFixture, only: [issue: 1, observe!: 1, run!: 3]
  import Phoenix.LiveViewTest

  alias Koba.Work
  alias Koba.Work.{Attempts, Questions}

  @main "#open-in-rex"
  @state "#run-steps button[data-works-now]"
  @select "-C here do session.select session_id=session:1"
  @front "open -b com.superlogical.rex"

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)
    root = agents!()
    app!(root)
    observe!([issue(7)])
    %{conn: %{conn | host: "localhost"}, root: root}
  end

  # Each try with a number has the tab `w<number>` with the pane `block:t<number>`.
  defp steps!(tries, fields \\ []) do
    tries =
      for {step, kind, state, tab} <- tries,
          do:
            {step, kind, state,
             if(tab, do: [window: "w#{tab}", block: "block:t#{tab}"], else: [])}

    {step, _, _, _} = List.last(tries)
    base = [mode: "steps", place: "rex", session: "session:1", step: step]
    run!(7, Keyword.merge(base, fields), tries)
  end

  defp open(conn) do
    {:ok, view, _} = live(conn, "/tickets/example/repo/7")
    view
  end

  # The page has the answer of Rex when it shows this button.
  defp button!(view, step), do: wait_until(fn -> has_element?(view, tab(step)) end)
  defp tab(step), do: "#run-step-#{step}-tab"

  defp lines(root) do
    case File.read(Path.join(root, "rex.log")) do
      {:ok, text} -> String.split(text, "\n", trim: true)
      _ -> []
    end
  end

  defp reads(root), do: Enum.count(lines(root), &(&1 =~ "window ls"))

  # What a click sends, without the read of the open tabs after it.
  defp click(view, root, selector) do
    before = length(lines(root))
    view |> element(selector) |> render_click()
    root |> lines() |> Enum.drop(before) |> Enum.reject(&(&1 =~ ~r/window ls|capture/))
  end

  defp shows(block),
    do: ["client ls --json", "block focus -s session:1 #{block}", @select, @front]

  test "K38-AC1 K38-AC9 the main button shows the step that works", %{conn: conn, root: root} do
    steps!([{13, "program", "done", 1}, {14, "claude", "working", 2}])
    view = open(conn)
    assert has_element?(view, @main, "Open in the Rex app")
    assert click(view, root, @main) == shows("block:t2")
    assert has_element?(view, "#flash-info", "The Rex app shows 14 Automated tests")
  end

  test "K38-AC2 K38-AC4 K38-AC9 all buttons show the newest try", %{conn: conn, root: root} do
    windows!(root, ~w(w1 w2 w3))

    steps!([
      {14, "claude", "done", 1},
      {16, "claude", "failed", 2},
      {16, "claude", "working", 3}
    ])

    view = open(conn)
    button!(view, 16)

    for selector <- [@main, @state, tab(16)] do
      assert click(view, root, selector) == shows("block:t3")
      assert has_element?(view, "#flash-info", "The Rex app shows 16 Release (2)")
    end
  end

  test "K38-AC2 K38-AC4 a correction is the newest try", %{conn: conn, root: root} do
    windows!(root, ~w(w1 w2))
    steps!([{9, "program", "failed", 1}, {9, "fix", "working", 2}])
    view = open(conn)
    button!(view, 9)
    assert has_element?(view, @state, "corrects a failure")
    assert click(view, root, tab(9)) == shows("block:t2")
    assert has_element?(view, "#flash-info", "The Rex app shows 09 Local checks, fix 1")
  end

  test "K38-AC3 the main button stays when no step works", %{conn: conn, root: root} do
    now = DateTime.utc_now(:second)
    done = [{13, "program", "done", 1}, {14, "claude", "done", 2}]

    for {tries, fields} <- [
          # Between two steps, and an open try without a tab.
          {done, [state: "working"]},
          {done ++ [{16, "claude", "starting", nil}], [state: "starting"]},
          {done, [state: "waits", step: 20]},
          {done, [state: "failed", finished_at: now]}
        ] do
      run = steps!(tries, fields)
      view = open(conn)
      refute has_element?(view, @state)
      assert click(view, root, @main) == shows("block:t2")
      Koba.Repo.delete!(run)
    end
  end

  test "K38-AC3 without a saved tab, or without Rex, there is no button", %{conn: conn} do
    for fields <- [[], [place: "headless", session: nil]] do
      run = steps!([{7, "claude", "working", nil}], fields)
      view = open(conn)
      refute has_element?(view, "button[phx-click=work-show]")
      Koba.Repo.delete!(run)
    end
  end

  test "K38-AC3 a question of the terminal has the only main button", context do
    steps!([{7, "claude", "working", 1}], state: "asks", message: "Run it?", block: "block:t1")
    view = open(context.conn)
    assert has_element?(view, "#decision #{@main}")
    refute has_element?(view, "#agent #{@main}")
    assert click(view, context.root, @main) == shows("block:t1")
    assert has_element?(view, "#flash-info", "The Rex app shows 07 Tests and code")
  end

  test "K38-AC3 with an open question too, the terminal has the only main button", context do
    run = steps!([{7, "claude", "working", 1}], state: "asks", block: "block:t1")
    Questions.ask(run, hd(Attempts.list(run)), [question()])
    view = open(context.conn)
    html = view |> render() |> LazyHTML.from_fragment()
    assert html |> LazyHTML.query(@main) |> Enum.count() == 1
    assert has_element?(view, "#decision #{@main}")
  end

  test "K38-AC4 only the state of the step that works is a button", %{conn: conn, root: root} do
    steps!([
      {12, "program", "done", 1},
      {13, "program", "failed", 2},
      {14, "claude", "working", 3}
    ])

    view = open(conn)
    html = view |> render() |> LazyHTML.from_fragment()
    assert html |> LazyHTML.query("#run-steps [data-works-now]") |> Enum.count() == 1

    assert has_element?(
             view,
             "#run-step-14 button[aria-label='works now, open 14 Automated tests in the Rex app']",
             "works now"
           )

    assert has_element?(view, "#run-step-12 span", "done")
    assert has_element?(view, "#run-step-13 span", "error")
    assert click(view, root, @state) == click(view, root, @main)
  end

  test "K38-AC5 a button for each step with an open newest tab", %{conn: conn, root: root} do
    windows!(root, ~w(w1 w4 w6))

    steps!([
      {7, "claude", "done", 1},
      # Closed.
      {9, "program", "done", 2},
      # The newest tab is closed, and the older one is open.
      {10, "claude", "failed", 4},
      {10, "claude", "done", 5},
      {12, "program", "done", nil},
      {14, "claude", "working", 6}
    ])

    view = open(conn)
    button!(view, 7)
    assert has_element?(view, tab(14))
    for step <- [9, 10, 12], do: refute(has_element?(view, tab(step)))

    label = "Open 07 Tests and code in the Rex app"
    assert has_element?(view, "#{tab(7)}[aria-label='#{label}']")
    assert click(view, root, tab(7)) == shows("block:t1")
    assert has_element?(view, "#flash-info", "The Rex app shows 07 Tests and code")
  end

  test "K38-AC7 a closed tab, and its button goes away", %{conn: conn, root: root} do
    # Rex still has the tab, because its other half is open.
    windows!(root, ~w(w1 w2))
    steps!([{13, "program", "done", 1}, {14, "claude", "working", 2}])
    view = open(conn)
    button!(view, 14)
    File.write!(Path.join(root, "focus.error"), ~s(Error: block target "block:t2" not found))

    assert click(view, root, tab(14)) == shows("block:t2")

    assert has_element?(
             view,
             "#flash-info",
             "The tab 14 Automated tests is closed. The Rex app shows the session of the ticket."
           )

    refute has_element?(view, "#flash-error")
    refute has_element?(view, tab(14))
    # The focus was on the button that is gone.
    assert_push_event(view, "focus-on", %{id: "open-in-rex"})
    wait_until(fn -> reads(root) == 2 end)
    _ = :sys.get_state(view.pid)
    refute has_element?(view, tab(14))
    assert has_element?(view, tab(13))
    assert has_element?(view, @main)
  end

  test "K38-AC8 the page shows each other error", %{conn: conn, root: root} do
    steps!([{14, "claude", "working", 2}])
    view = open(conn)

    for {text, message} <- [
          {"Error: the server does not answer", "the server does not answer"},
          {~s(Error: block target "block:t2" not found: session scope: session "session:1" not found),
           "The Rex session of this ticket is closed."}
        ] do
      File.write!(Path.join(root, "focus.error"), text)
      assert click(view, root, @main) == Enum.take(shows("block:t2"), 2)
      assert has_element?(view, "#flash-error", message)
      refute has_element?(view, "#flash-info")
    end

    # A good click also removes the old error.
    File.rm!(Path.join(root, "focus.error"))
    click(view, root, @main)
    refute has_element?(view, "#flash-error")
  end

  test "K38-AC10 a new tab moves nothing", %{conn: conn, root: root} do
    windows!(root, ~w(w1 w2))
    run = steps!([{13, "program", "done", 1}])
    view = open(conn)
    button!(view, 13)

    {:ok, _} =
      Attempts.start(run, Attempts.list(run), 14, "claude", window: "w2", block: "block:t2")

    Work.broadcast()
    button!(view, 14)
    assert Enum.uniq(lines(root)) == ["window ls -s session:1 --json"]
  end

  test "K38-AC11 a run on another computer", %{conn: conn, root: root} do
    app!(root, "tailscale")
    windows!(root, ["w2"])
    steps!([{14, "claude", "working", 2}], server: "mini")
    view = open(conn)
    button!(view, 14)
    click(view, root, tab(14))
    assert has_element?(view, "#flash-info", "The Rex app shows 14 Automated tests")
    wait_until(fn -> reads(root) == 2 end)
    assert length(lines(root)) == 5
    assert Enum.all?(lines(root), &String.starts_with?(&1, "-S mini "))
  end

  test "K38-AC12 one read, also when Rex does not answer", %{conn: conn, root: root} do
    File.write!(Path.join(root, "slow"), "")
    windows!(root, ~w(w1 w2))
    run = steps!([{13, "program", "done", 1}, {14, "claude", "working", nil}])
    view = open(conn)
    wait_until(fn -> reads(root) == 1 end)
    assert has_element?(view, @main)
    refute has_element?(view, tab(13))
    refute has_element?(view, "#flash-error")

    for n <- 1..10 do
      Work.update(run, events: [%{"event" => "say", "text" => "Event #{n}", "at" => n}])
      Work.broadcast()
      _ = :sys.get_state(view.pid)
    end

    assert has_element?(view, "#live-events", "Event 10")
    assert reads(root) == 1

    # A new tab makes the second read. The first one is still without an answer.
    Attempts.update(List.last(Attempts.list(run)), window: "w2", block: "block:t2")
    Work.broadcast()
    wait_until(fn -> reads(root) == 2 end)
    # An answer that is not for the newest read does not count.
    send(view.pid, {:work_tabs, make_ref(), {:ok, ["w1"]}})
    refute has_element?(view, tab(13))
    File.rm!(Path.join(root, "slow"))
    button!(view, 14)
    assert has_element?(view, tab(13))
  end

  test "K38-AC12 an error of Rex gives no button and no second read", context do
    %{conn: conn, root: root} = context
    steps!([{14, "claude", "working", 2}])
    view = open(conn)
    wait_until(fn -> Task.Supervisor.children(Koba.Work.Programs) == [] end)

    for _ <- 1..3 do
      Work.broadcast()
      _ = :sys.get_state(view.pid)
    end

    assert reads(root) == 1
    refute has_element?(view, tab(14))
    refute has_element?(view, "#flash-error")
    assert has_element?(view, @main)
  end

  test "K38-AC3 K38-AC5 the end of the run reads the open tabs again", context do
    %{conn: conn, root: root} = context
    windows!(root, ~w(w1 w2))
    # The session of the ticket stays, because another tab is open.
    File.write!(Path.join(root, "other"), "")
    steps!([{13, "program", "done", 1}, {14, "claude", "working", 2}], block: "block:t2")
    view = open(conn)
    button!(view, 14)
    assert reads(root) == 1

    # The stop closes the tab of the open try.
    windows!(root, ["w1"])
    view |> element("button[phx-click=work-stop]", "Stop the agent") |> render_click()
    wait_until(fn -> not has_element?(view, tab(14)) end)
    assert "block close -s session:1 block:t2" in lines(root)
    assert reads(root) == 2
    assert has_element?(view, tab(13))
    assert has_element?(view, @main)
  end

  test "K38-AC13 a person that Koba does not know", %{conn: conn, root: root} do
    windows!(root, ["w2"])
    run = steps!([{14, "claude", "working", 2}])
    view = open(%{conn | host: "100.64.0.1"})
    assert has_element?(view, "#run-step-14 span", "works now")
    refute has_element?(view, "button[phx-click=work-show]")

    for more <- [%{}, %{"step" => "14"}] do
      render_hook(view, "work-show", Map.put(more, "id", run.id))
      assert has_element?(view, "#flash-error", "Koba does not know you")
    end

    assert lines(root) == []
  end

  test "K38-AC14 a step without a tab, and a text that is not a step", context do
    %{conn: conn, root: root} = context
    run = steps!([{13, "program", "done", nil}, {14, "claude", "working", 2}])
    view = open(conn)

    for step <- ["13", "5", "99", "", "14\n", "14; ls", "-1", 14, %{}] do
      render_hook(view, "lv:clear-flash", %{})
      render_hook(view, "work-show", %{"id" => run.id, "step" => step})
      assert has_element?(view, "#flash-error", "This step has no tab in Rex."), inspect(step)
    end

    assert Enum.reject(lines(root), &(&1 =~ "window ls")) == []
  end
end
