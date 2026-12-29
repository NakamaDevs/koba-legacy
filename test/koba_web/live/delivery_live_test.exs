defmodule KobaWeb.DeliveryLiveTest do
  use KobaWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Koba.ApiFixture

  alias Koba.Api.Pages
  alias Koba.Pulls

  setup do
    start_supervised!(Koba.Jido)
    :ok
  end

  test "K60-AC1 K60-AC3 Home and the API share the same priorities", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#cycle-overview")
    assert has_element?(view, "#drafts-unread")
    cycle = %{"source" => "status", "current" => true}

    observe!(
      "example/one",
      for(n <- 1..6, do: issue(n, cycle: cycle, priority: if(n == 5, do: 1, else: 2)))
    )

    assert has_element?(view, "#cycle-priorities li:first-child a[data-item='example/one/5']")
    assert has_element?(view, "#cycle-priorities li:nth-child(6)")
    assert has_element?(view, "#cycle-all")
    assert {:ok, answer} = Pages.read(%{"name" => "home"})
    data = answer |> Jason.encode!() |> Jason.decode!()
    assert data["summary"]["current_cycle"]["total"] == 6
    assert hd(data["parts"]["priorities"])["number"] == 5
  end

  test "K60-AC2 K60-AC3 review drafts without a ticket and refresh the list", %{conn: conn} do
    old = DateTime.utc_now() |> DateTime.add(-21, :day) |> DateTime.to_iso8601()

    drafts =
      for n <- 1..6 do
        %{
          "title" => "Draft #{n}",
          "url" => "https://example.test/app/pull/#{n}",
          "branch" => "updates",
          "closes" => [],
          "updated_at" => old,
          "draft" => true,
          "number" => n,
          "assignee" => "example"
        }
      end

    read = fn items -> Pulls.observe(["example/app"], fn _, _ -> {:ok, items} end) end
    :ok = read.(drafts)
    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#old-drafts a[href='https://example.test/app/pull/1']", "Draft 1")
    assert has_element?(view, "#old-drafts", "example")
    refute has_element?(view, "#old-drafts li:nth-child(4)")
    view |> element("#drafts-more") |> render_click()
    assert has_element?(view, "#old-drafts li:nth-child(6)")
    assert {:ok, answer} = Pages.read(%{"name" => "home"})
    data = answer |> Jason.encode!() |> Jason.decode!()
    assert data["summary"]["drafts"]["total"] == 6
    assert {:ok, part} = Pages.read(%{"name" => "home", "part" => "old_drafts"})
    page = part |> Jason.encode!() |> Jason.decode!()
    assert Enum.map(page["parts"]["old_drafts"], & &1["number"]) == Enum.to_list(1..6)
    :ok = read.([])
    refute has_element?(view, "#old-drafts li")
    refute has_element?(view, "#drafts-more")
  end
end
