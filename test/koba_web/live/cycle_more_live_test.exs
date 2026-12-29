defmodule KobaWeb.CycleMoreLiveTest do
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Koba.{Config, Observer, Unplaced, Workspace}
  alias Koba.Tickets.Issue

  setup {Koba.FolderFixture, :folder}

  setup do
    start_supervised!(Koba.Jido)
    :ok
  end

  defp issue(number, current) do
    %Issue{
      number: number,
      title: "Synthetic #{number}",
      url: "https://example.test/issues/#{number}",
      created_at: ~U[2026-12-14 08:00:00Z],
      board_status: "Todo",
      cycle: %{"source" => "status", "current" => current}
    }
  end

  defp read(answer) do
    Application.put_env(:koba, :read_tracker, fn _ -> answer end)
    on_exit(fn -> Application.delete_env(:koba, :read_tracker) end)
    Observer.read(["example/one"])
  end

  test "K47-AC9 koba.json changes the default, and the address wins", %{
    conn: conn,
    tmp_dir: root
  } do
    read({:ok, %{issues: [issue(1, true), issue(2, false)], tags: []}})
    path = Path.join(root, "koba.json")
    File.write!(path, ~s({"schema_version": 1, "first_view": "all"}))
    :ok = Workspace.read_config(path)

    {:ok, view, _html} = live(conn, ~p"/tickets")
    assert has_element?(view, "#ticket-example-one-2")
    view |> element("#cycle-filter a", "Current cycle") |> render_click()
    path = assert_patch(view)
    refute has_element?(view, "#ticket-example-one-2")
    {:ok, view, _html} = live(conn, path)
    refute has_element?(view, "#ticket-example-one-2")

    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#cycle-filter [aria-current=true]", "All open")
  end

  test "K47-AC9 a wrong default is an error, and the normal one is not in the file" do
    assert {:error, message} = Config.normalize(%{"schema_version" => 1, "first_view" => "x"})
    assert message =~ "first_view"
    refute Config.encode(Config.empty()) =~ "first_view"
    assert Config.encode(%{Config.empty() | "first_view" => "all"}) =~ ~s("first_view": "all")
  end

  test "K47-AC10 the tickets of the cycle that have no repository", %{conn: conn} do
    found =
      for {number, in_cycle} <- [{"EX-1", true}, {"EX-2", false}] do
        %{
          "number" => number,
          "aliases" => [],
          "title" => "Synthetic",
          "url" => "https://example.test/#{number}",
          "project" => nil,
          "in_cycle" => in_cycle
        }
      end

    Unplaced.observe(fn _ -> {:ok, found} end)
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#unplaced-count", "1 of them in the current cycle")
    {:ok, view, _html} = live(conn, ~p"/tickets")
    assert has_element?(view, "#unplaced", "1 of them in the current cycle")
  end

  test "K47-AC11 a tracker that does not answer is on the page until it answers", %{conn: conn} do
    good = {:ok, %{issues: [issue(1, true)], tags: []}}
    read(good)

    for page <- [~p"/", ~p"/tickets", ~p"/tickets?repos=example/one"] do
      read(good)
      {:ok, view, _html} = live(conn, page)
      refute has_element?(view, "#no-answer")
      read({:error, {:http, 502}})
      assert has_element?(view, "#no-answer", "example/one")
      # The last good tickets stay.
      assert render(view) =~ "example/one"
      read(good)
      refute has_element?(view, "#no-answer")
    end

    read({:error, {:http, 502}})
    {:ok, view, _html} = live(conn, ~p"/tickets")
    assert has_element?(view, "#ticket-example-one-1")
    {:ok, view, _html} = live(conn, ~p"/tickets?repos=example/two")
    refute has_element?(view, "#no-answer")
  end
end
