defmodule KobaWeb.UnplacedLiveTest do
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Koba.Unplaced

  setup do
    start_supervised!(Koba.Jido)
    Koba.ApiFixture.observe!([Koba.ApiFixture.issue(1)])
  end

  defp observe(tickets),
    do: :ok = Unplaced.observe(fn _config -> {:ok, tickets} end)

  defp found(number, project),
    do: %{
      "number" => "EX-#{number}",
      "aliases" => [],
      "title" => "Synthetic #{number}",
      "url" => "https://example.test/EX-#{number}",
      "project" => project
    }

  test "K39-AC5 Tickets and Home show the tickets that have no repository", %{conn: conn} do
    {:ok, list, _} = live(conn, ~p"/tickets")
    {:ok, home, _} = live(conn, ~p"/")
    refute has_element?(list, "#unplaced")
    refute has_element?(home, "#unplaced-count")

    shop = for n <- 1..25, do: found(n, %{"id" => "p9", "name" => "Shop"})
    observe([found(30, nil) | shop])

    assert has_element?(list, "#unplaced", "Tickets with no repository (26)")
    assert has_element?(list, "#unplaced [data-project=p9]", "Shop")
    assert has_element?(list, "#unplaced [data-project=p9]", "is not in koba.json")
    assert has_element?(list, "#unplaced [data-project=p9] pre", ~s({"id": "p9", "name": "Shop"}))
    assert has_element?(list, ~s(#unplaced a[href="https://example.test/EX-1"]), "Synthetic 1")
    assert has_element?(list, "#unplaced [data-project=p9]", "and 5 more")
    assert has_element?(list, "#unplaced [data-project=none]", "No project (1)")
    refute has_element?(list, "#unplaced [data-project=none] pre")
    assert has_element?(home, "#unplaced-count", "26 open tickets")
    assert has_element?(home, ~s(#unplaced-count a[href="/tickets#unplaced"]))

    # The page of one repository is not about them.
    {:ok, one, _} = live(conn, ~p"/tickets?#{[repos: "example/repo"]}")
    refute has_element?(one, "#unplaced")
  end
end
