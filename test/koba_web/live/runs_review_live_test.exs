defmodule KobaWeb.RunsReviewLiveTest do
  @moduledoc "The page Review of the runs: the weekly limit of the subscription for the review (#168)."
  use KobaWeb.ConnCase, async: false

  import Koba.AgentFixture
  import Phoenix.LiveViewTest

  alias Koba.{RunsReview, Tasks}

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)
    agents!()
    %{conn: %{conn | host: "localhost"}}
  end

  defp look!(percent) do
    run = Tasks.open(RunsReview.id(), "schedule")

    Tasks.Program.keep(run, %{
      "usage" => %{
        "payment" => "subscription",
        "limits" => [%{"name" => "weekly_all", "percent" => percent, "resets_at" => "not known"}]
      }
    })
  end

  test "the page shows the weekly limit of the review with the present percentage, and saves it",
       %{
         conn: conn
       } do
    {:ok, view, _} = live(conn, ~p"/runs-review")
    assert has_element?(view, "#review-settings-form input[name=weekly][value='90']")
    assert has_element?(view, "#weekly-now", "a percentage that is not known")
    assert has_element?(view, "#review-settings", "no number for one day")
    refute has_element?(view, "#review-stopped")

    look!(93)
    {:ok, view, _} = live(conn, ~p"/runs-review")
    assert has_element?(view, "#weekly-now", "now at 93 percent")

    assert has_element?(
             view,
             "#review-stopped",
             "is at 93 percent, and the review stops above 90 percent. Koba used no model"
           )

    view
    |> form("#review-settings-form", %{"minutes" => "60", "limit" => "3", "weekly" => "95"})
    |> render_submit()

    assert RunsReview.weekly() == 95
    assert has_element?(view, "#review-settings-form input[name=weekly][value='95']")
    refute has_element?(view, "#review-stopped")
  end
end
