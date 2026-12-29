defmodule KobaWeb.WorkPhoneTest do
  use KobaWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Koba.ApiFixture

  alias Koba.{Observer, Repo}

  @cycle %{"source" => "status", "current" => true}

  @moduletag :capture_log

  setup do
    start_supervised!(Koba.Jido)
    :ok
  end

  defp tickets! do
    observe!([
      issue(1, cycle: @cycle, priority: 2),
      issue(2, cycle: %{@cycle | "current" => false}, priority: 1),
      issue(3, cycle: @cycle, priority: 4)
    ])

    observe!("example/another", [issue(4, cycle: @cycle, priority: 1)])
  end

  defp fail!(repository) do
    Application.put_env(:koba, :read_tracker, fn _ -> {:error, {:http, 502}} end)
    on_exit(fn -> Application.delete_env(:koba, :read_tracker) end)
    Observer.read([repository])
  end

  defp href(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute("href")
  end

  test "K82-AC11 search and repository need no disclosure", %{conn: conn} do
    tickets!()
    {:ok, view, _} = live(conn, "/")
    assert has_element?(view, "#work-search:not(.hidden) #work-query")
    assert has_element?(view, "#work-search:not(.hidden) #work-repo")
    assert has_element?(view, "label[for=work-repo]", "Repository")
    refute has_element?(view, "#work-panel-filters #work-repo")
    for key <- ~w(focus attention all), do: assert(has_element?(view, "#work-views #view-#{key}"))
  end

  test "K82-AC11 the closed disclosure keeps its count and its chips", %{conn: conn} do
    tickets!()
    {:ok, view, _} = live(conn, "/?view=high&order=date")
    assert has_element?(view, "#work-tools-filters[aria-expanded=false]", "3")
    assert has_element?(view, "#work-panel-filters.hidden")
    for key <- ~w(cycle view order), do: assert(has_element?(view, "#clear-#{key}"))
    view |> element("#work-tools-filters") |> render_click()
    view |> element("#view-due") |> render_click()
    assert has_element?(view, "#work-tools-filters[aria-expanded=true]", "3")
  end

  test "K82-AC11 each filter clears by itself and the address holds the others", %{conn: conn} do
    tickets!()
    all = %{"repo" => "example/repo", "q" => "Synthetic", "view" => "high"}
    path = "/?" <> URI.encode_query(all)

    for {key, gone, extra} <- [
          {"repo", "repo", %{}},
          {"q", "q", %{}},
          {"view", nil, %{"view" => "all"}},
          {"cycle", nil, %{"cycle" => "all"}}
        ] do
      {:ok, view, _} = live(conn, path)
      view |> element("#clear-#{key}") |> render_click()
      %{query: query} = view |> assert_patch() |> URI.parse()
      expected = all |> Map.delete(gone) |> Map.merge(extra)
      assert URI.decode_query(query) == expected
      refute has_element?(view, "#clear-#{key}")

      {:ok, again, _} = live(conn, "/?" <> query)
      refute has_element?(again, "#clear-#{key}")

      for other <- ~w(repo q view cycle) -- [key],
          do: assert(has_element?(again, "#clear-#{other}"))
    end
  end

  test "K82-AC1 a ticket outside the filters stays open and says why", %{conn: conn} do
    tickets!()

    for {query, reason} <- [
          {"item=example/repo/2", "outside the current cycle"},
          {"item=example/repo/3", "does not match Focus"},
          {"item=example/repo/1&q=nothing", "does not match the search"}
        ] do
      {:ok, view, _} = live(conn, "/?" <> query)
      assert has_element?(view, "#selected-ticket #outside-list", reason)
    end

    {:ok, view, _} = live(conn, "/?repo=example/repo&item=example/repo/1")
    view |> form("#work-filters", %{"find" => %{"repo" => ""}}) |> render_change()
    assert has_element?(view, "#selected-ticket", "example/repo #1")
    observe!([issue(3, cycle: @cycle)])
    assert has_element?(view, "#selected-ticket", "example/repo #1")
    assert has_element?(view, "#outside-list", "no longer in the open tickets")
    refute has_element?(view, "#selected-ticket [phx-click=work-open]")
  end

  test "K82-AC1 a missing ticket has its own state and no other ticket opens", %{conn: conn} do
    tickets!()
    {:ok, view, _} = live(conn, "/?item=example/repo/999")
    refute has_element?(view, "#selected-ticket")
    assert has_element?(view, "#item-unavailable", "Koba has no saved ticket example/repo/999")
    {:ok, view, _} = live(conn, "/?repo=example/repo&item=example/another/4")
    refute has_element?(view, "#selected-ticket")
    assert has_element?(view, "#item-unavailable", "not in the selected repository")

    for bad <- ["nothing", "a/b/c/d", "example/repo/", "example/repo/99999999999999999999"] do
      {:ok, view, _} = live(conn, "/?" <> URI.encode_query(item: bad))
      assert has_element?(view, "#item-unavailable")
    end
  end

  test "K55-AC4 the full ticket returns to the same work", %{conn: conn} do
    tickets!()

    run!(1, [mode: "steps"], [{9, "program", "failed", [proof: %{"status" => 2}]}])

    state = %{
      "repo" => "example/repo",
      "q" => "Synthetic",
      "cycle" => "all",
      "view" => "high",
      "item" => "example/repo/1",
      "evidence" => "failures"
    }

    {:ok, view, _} = live(conn, "/?" <> URI.encode_query(state))
    [full] = href(view, "#full-ticket")
    {:ok, ticket, _} = live(conn, full)
    assert has_element?(ticket, "#evidence-failures[aria-current=true]")
    ticket |> element("#evidence-failures") |> render_click()
    [back] = href(ticket, "#back-to-work")
    assert %{path: "/", host: nil, query: query, fragment: "selected-ticket"} = URI.parse(back)
    assert URI.decode_query(query) == state
    {:ok, view, _} = live(conn, "/?" <> query)
    assert has_element?(view, "#selected-ticket", "example/repo #1")
  end

  test "K55-AC4 the ticket board and a missing ticket also return to the same list", %{conn: conn} do
    tickets!()
    {:ok, view, _} = live(conn, "/tickets?repos=example/repo&cycle=all&order=date")
    [full] = href(view, "#ticket-example-repo-2 a[href^='/tickets/example/repo/2']")
    {:ok, ticket, _} = live(conn, full)
    [back] = href(ticket, "#back-to-work")
    assert %{path: "/tickets", query: query, fragment: "ticket-example-repo-2"} = URI.parse(back)

    assert URI.decode_query(query) ==
             %{"repos" => "example/repo", "cycle" => "all", "order" => "date"}

    list = "/?q=Synthetic"
    missing = "/tickets/example/repo/999?" <> URI.encode_query(back: list)
    assert {:error, {:live_redirect, %{to: ^list}}} = live(conn, missing)
    outside = "/tickets/example/repo/999?" <> URI.encode_query(back: "//evil.test")
    assert {:error, {:live_redirect, %{to: "/tickets"}}} = live(conn, outside)
  end

  test "K55-AC4 a return address outside Koba is ignored", %{conn: conn} do
    tickets!()

    for bad <- [
          "//evil.test",
          "https://evil.test/",
          "javascript:alert(1)",
          "/\\evil.test",
          "/\t/evil.test",
          "/sign-out",
          "/tickets/../sign-out",
          "/%2Fevil.test",
          "?q=1",
          ""
        ] do
      {:ok, view, _} = live(conn, "/tickets/example/repo/1?" <> URI.encode_query(back: bad))
      refute has_element?(view, "#back-to-work")
      refute render(view) =~ "evil.test"
    end

    {:ok, view, _} = live(conn, "/tickets/example/repo/1?back[]=/")
    refute has_element?(view, "#back-to-work")
  end

  test "K82-AC11 no read, a failed read, an old read and no match are different", %{conn: conn} do
    {:ok, view, _} = live(conn, "/")
    assert has_element?(view, "#work-unread", "Koba has not read any tickets yet")
    refute has_element?(view, "#empty-work")

    fail!("example/repo")
    assert has_element?(view, "#work-read-failed", "The first read of the tickets failed")
    refute has_element?(view, "#work-unread")
    refute has_element?(view, "#empty-work")

    tickets!()
    {:ok, view, _} = live(conn, "/?q=nothing")
    assert has_element?(view, "#empty-work", "No tickets match these filters")
    refute has_element?(view, "#work-read-old")

    old = DateTime.utc_now(:second) |> DateTime.add(-2, :day)
    Repo.update_all(Koba.Observer.Read, set: [read_at: old])
    {:ok, view, _} = live(conn, "/?item=example/repo/1")
    assert has_element?(view, "#work-read-old", "at least a day old")

    fail!("example/repo")
    assert has_element?(view, "#no-answer")
    {:ok, other, _} = live(conn, "/?repo=example/another")
    refute has_element?(other, "#no-answer")
  end
end
