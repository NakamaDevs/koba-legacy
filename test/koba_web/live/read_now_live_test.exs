defmodule KobaWeb.ReadNowLiveTest do
  @moduledoc "\"Read now\" on the page of a ticket. See `docs/specs/k90-one-true-state.md`."
  use KobaWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Koba.ApiFixture, only: [issue: 1, issue: 2, observe!: 1, observe!: 2]
  import Phoenix.LiveViewTest

  alias Koba.Observer.One

  @page "/tickets/example/repo/1"
  @badge "[data-state-badge]"

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    start_supervised!({One, pause: 0})
    observe!([issue(1), issue(2)])
    observe!("example/other", [issue(3)])
    test = self()

    # Each read of all tickets is an error of the test.
    Application.put_env(:koba, :read_tracker, fn name ->
      send(test, {:all, name}) && {:error, "no"}
    end)

    on_exit(fn ->
      Application.delete_env(:koba, :read_one)
      Application.delete_env(:koba, :read_tracker)
    end)

    %{conn: %{conn | host: "localhost"}}
  end

  defp tracker!(answer) do
    test = self()

    Application.put_env(:koba, :read_one, fn repository, number, _config ->
      send(test, {:one, repository, number})
      answer
    end)
  end

  defp one(number, closed_at \\ nil),
    do: {:ok, %{issue: issue(number, title: "Read now"), tags: [], closed_at: closed_at}}

  defp press(view) do
    view |> element("#read-now") |> render_click()
    render_async(view)
  end

  test "K55-AC11 one press shows that the issue closed, and that it opened again", %{conn: conn} do
    {:ok, view, _} = live(conn, @page)
    refute has_element?(view, @badge, "Done")

    tracker!(one(1, ~U[2026-12-28 09:00:00Z]))
    press(view)
    assert has_element?(view, @badge, "Done")
    assert has_element?(view, "h1", "Read now")
    assert_received {:one, "example/repo", "1"}

    tracker!(one(1))
    press(view)
    assert has_element?(view, @badge, "Not started")
    refute has_element?(view, @badge, "Done")
    assert_received {:one, "example/repo", "1"}

    # No other ticket and no other repository.
    refute_received {:one, _, _}
    refute_received {:all, _}
  end

  test "K55-AC12 the time of the read, and why a read failed", %{conn: conn} do
    {:ok, view, _} = live(conn, @page)
    assert has_element?(view, "#last-read", ~r/Last read: \d{4}-\d\d-\d\d \d\d:\d\d UTC/)
    refute has_element?(view, "#read-error")

    tracker!({:error, "no network"})
    capture_log(fn -> press(view) end)
    assert has_element?(view, "#read-error", "Koba could not read this ticket")
    assert has_element?(view, @badge, "Not started")
    assert has_element?(view, "h1", "Synthetic 1")

    # Another page of the ticket also says it.
    {:ok, other, _} = live(conn, @page)
    assert has_element?(other, "#read-error", "The state is from the read before")

    tracker!(one(1))
    press(view)
    refute has_element?(view, "#read-error")
  end

  test "K55-AC12 a second press at once says when the next one is possible", %{conn: conn} do
    stop_supervised!(One)
    start_supervised!(One)
    tracker!(one(1))
    {:ok, view, _} = live(conn, @page)
    press(view)
    press(view)
    assert has_element?(view, "#read-error", "The next read is possible in")
    assert_received {:one, _, _}
    refute_received {:one, _, _}
  end

  test "K55-AC13 the address of a ticket that Koba does not know", %{conn: conn} do
    tracker!(one(9))
    {:ok, view, _} = live(conn, "/tickets/example/repo/9")
    assert has_element?(view, "h1", "#9 Read now")
    assert_received {:one, "example/repo", "9"}
    refute_received {:all, _}
    {:ok, tickets, _} = live(conn, "/tickets?cycle=all")
    assert has_element?(tickets, "#ticket-example-repo-9")

    # A closed one also has its page.
    tracker!(one(10, ~U[2026-12-28 09:00:00Z]))
    {:ok, view, _} = live(conn, "/tickets/example/repo/10")
    assert has_element?(view, @badge, "Done")
  end

  test "K55-AC13 a pull request, a wrong number, and an unknown repository", %{conn: conn} do
    tracker!({:error, "11 is a pull request, and not a ticket"})

    capture_log(fn ->
      assert {:error, {:live_redirect, %{to: "/tickets", flash: flash}}} =
               live(conn, "/tickets/example/repo/11")

      assert flash["error"] =~ "pull request"
    end)

    tracker!({:error, :not_found})
    assert {:error, {:live_redirect, _}} = live(conn, "/tickets/example/repo/12")
    assert_received {:one, _, "11"}
    assert_received {:one, _, "12"}
    # Koba asks nothing about a repository that it does not know.
    assert {:error, {:live_redirect, _}} = live(conn, "/tickets/stranger/repo/1")
    refute_received {:one, _, _}
  end
end
