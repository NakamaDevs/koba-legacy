defmodule KobaWeb.TerminalDecisionTest do
  @moduledoc "An answer is for one question in one pane. See `docs/specs/k66-agent-continuity.md`."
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
    view |> element("#agent button", "Show the terminal") |> render_click()
    wait_until(fn -> has_element?(view, "#agent button[phx-value-key='1']") end)
    File.write!(Path.join(root, "rex.log"), "")
    %{root: root, run: run, view: view}
  end

  defp press(view), do: view |> element("#agent button[phx-value-key='1']") |> render_click()
  defp keys(root), do: Regex.scan(~r/send-key .*/, read(root, "rex.log"))

  test "K66-AC9 a changed question refuses the old answer", %{root: root, view: view} do
    # The false Rex shows another question with this file.
    File.write!(Path.join(root, "trust"), "")
    assert press(view) =~ "The terminal question changed"
    assert keys(root) == []
    wait_until(fn -> has_element?(view, "[data-screen]", "I trust") end)
  end

  test "K66-AC9 another pane refuses the old answer", %{root: root, view: view, run: run} do
    scope = Map.put(run.rex_scope, "block", "block:other")
    Work.update(run, block: "block:other", rex_scope: scope)
    assert press(view) =~ "The terminal question changed"
    assert keys(root) == []
  end

  test "K66-AC9 a second click sends nothing", %{root: root, view: view} do
    press(view)
    press(view)
    assert length(keys(root)) == 1
  end
end
