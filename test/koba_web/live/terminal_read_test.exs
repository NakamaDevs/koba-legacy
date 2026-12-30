defmodule KobaWeb.TerminalReadTest do
  @moduledoc "The page reads a terminal that it shows again on a timer, and soon after a key. See #146."
  use KobaWeb.ConnCase, async: false

  import Koba.AgentFixture
  import Phoenix.LiveViewTest

  alias Koba.{Observer, Work}
  alias Koba.Tickets.Issue

  setup %{conn: conn} do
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
    {:ok, ticket} = Koba.Board.ticket("example/repo", 1)
    {:ok, run} = Work.start(ticket, %{"place" => "rex"})
    run = wait_for(run.id, & &1.block)
    wait_until(fn -> :sys.get_state(Work.Server).programs == %{} end)
    {:ok, view, _} = live(%{conn | host: "localhost"}, ~p"/tickets/example/repo/1")
    %{root: root, run: run, view: view}
  end

  defp show(view) do
    view |> element("#agent button", "Show the terminal") |> render_click()
    wait_until(fn -> has_element?(view, "#agent button[phx-value-key='1']") end)
  end

  defp reads(view), do: :sys.get_state(view.pid).socket.private.work_reads
  defp captures(root), do: length(Regex.scan(~r/capture .*/, read(root, "rex.log")))

  test "#146 a page that shows no terminal has no timer", %{view: view} do
    assert reads(view).timers == %{}
  end

  test "#146 the timer reads the terminal again while the page shows it", %{
    root: root,
    run: run,
    view: view
  } do
    show(view)
    timer = reads(view).timers[run.id]
    assert Process.read_timer(timer) <= 1000

    # The false Rex shows another text with this file.
    File.write!(Path.join(root, "trust"), "")
    send(view.pid, {:work_tick, run.id})
    wait_until(fn -> has_element?(view, "[data-screen]", "I trust") end)
    assert is_reference(reads(view).timers[run.id])
  end

  test "#146 the timer starts no second read while one is in progress", %{
    root: root,
    run: run,
    view: view
  } do
    show(view)
    wait_until(fn -> reads(view).reading == %{} end)
    before = captures(root)
    started = System.monotonic_time(:millisecond)

    :sys.replace_state(view.pid, fn state ->
      put_in(state.socket.private.work_reads.reading[run.id], started)
    end)

    old = reads(view).timers[run.id]
    send(view.pid, {:work_tick, run.id})
    assert %{reading: reading, timers: timers} = reads(view)
    assert reading[run.id] == started
    assert is_reference(timers[run.id]) and timers[run.id] != old
    assert captures(root) == before
  end

  test "#146 the timer stops when the page hides the terminal", %{run: run, view: view} do
    show(view)
    timer = reads(view).timers[run.id]
    view |> element("#agent button", "Hide") |> render_click()
    assert reads(view).timers == %{}
    assert Process.read_timer(timer) == false

    # A late message of the timer starts no read and no timer.
    send(view.pid, {:work_tick, run.id})
    assert reads(view) == %{timers: %{}, keys: %{}, reading: %{}}
  end

  test "#146 the timer stops when the run ends", %{run: run, view: view} do
    show(view)
    timer = reads(view).timers[run.id]
    assert :ok = Work.stop(run)
    wait_until(fn -> reads(view).timers == %{} end)
    assert Process.read_timer(timer) == false
  end

  test "#146 a key reads the terminal after 150 ms, and one more time 700 ms later", %{
    root: root,
    run: run,
    view: view
  } do
    show(view)
    view |> element("#agent button[phx-value-key='1']") |> render_click()
    assert [soon, later] = reads(view).keys[run.id]
    # On a slow computer, the first timer is possibly at its end.
    assert Process.read_timer(soon) in [false | Enum.to_list(0..150)]
    assert Process.read_timer(later) in 151..850

    # The false Rex shows another text with this file.
    File.write!(Path.join(root, "trust"), "")
    send(view.pid, {:work_read, run.id})
    wait_until(fn -> has_element?(view, "[data-screen]", "I trust") end)
  end
end
