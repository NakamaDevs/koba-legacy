defmodule KobaWeb.SlowLiveTest do
  @moduledoc "The page Slow delivery (#54). See `Koba.Delivery.Slow`."
  use KobaWeb.ConnCase, async: false

  import Koba.AgentFixture
  import Phoenix.LiveViewTest

  alias Koba.Repo
  alias Koba.Work.{Attempt, Run}

  @commit String.duplicate("c", 40)

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)
    agents!()
    %{conn: %{conn | host: "localhost"}}
  end

  # A run of today that ran the same check in step 9 and in step 12.
  defp run!(number, days_ago, minutes) do
    started = DateTime.add(DateTime.utc_now(:second), -days_ago * 86_400 - 3_600 * 3)

    run =
      Repo.insert!(%Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: to_string(number),
        title: "Synthetic",
        place: "headless",
        mode: "steps",
        clone: "/tmp/none",
        folder: ".",
        branch: "main",
        started_at: started,
        finished_at: DateTime.add(started, minutes * 60),
        changed_at: started
      })

    for {step, position, from} <- [{9, 1, 0}, {12, 2, 10}] do
      Repo.insert!(%Attempt{
        run_id: run.id,
        position: position,
        step: step,
        attempt: 1,
        kind: "program",
        state: "done",
        proof: %{
          "commit" => @commit <> to_string(number),
          "programs" => [%{"program" => "mise run verify"}]
        },
        started_at: DateTime.add(started, from * 60),
        finished_at: DateTime.add(started, (from + 9) * 60)
      })
    end
  end

  test "an empty Koba says that it has no finding and no run", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/slow")
    assert has_element?(view, "#no-findings", "No finding")
    assert has_element?(view, "#no-projects", "No run with steps")
    assert has_element?(view, "#no-unreliable")
    assert has_element?(view, "a[href='/slow']", "Slow delivery")
  end

  test "the first finding names the check that ran two times, and one click makes its draft", %{
    conn: conn
  } do
    run!(1, 1, 60)
    {:ok, view, _} = live(conn, ~p"/slow")
    finding = "#finding-repeated_check-example-repo"
    assert has_element?(view, finding, "`mise run verify` ran 2 times for the same commit")
    assert has_element?(view, finding, "The repeats used 9 min.")
    assert has_element?(view, finding <> " [data-saves]", "each week")
    assert has_element?(view, "#projects", "example/repo")
    assert has_element?(view, "#projects", "1 commits, 9 min")

    assert has_element?(view, finding <> " button", "Make a ticket")
    view |> element(finding <> " button") |> render_click()
    {path, _flash} = assert_redirect(view)
    assert path =~ "/plan?repos=example%2Frepo"

    assert [plan] = Repo.all(Koba.Planner.Plan)
    assert plan.source =~ "slow:example/repo:repeated_check:"
    assert [item] = Repo.preload(plan, :items).items
    assert item.title =~ "Make the delivery faster"
    assert item.spec =~ "No check, no test, and no approval goes away."

    {:ok, view, _} = live(conn, ~p"/slow")
    assert has_element?(view, finding <> " button", "Open the draft")
  end

  test "the action slow_draft makes the same draft as the button, one time (K84)" do
    run!(1, 1, 60)
    assert [%{key: key} | _] = Koba.Delivery.Slow.report().findings

    assert {:ok, %{new: true, plan: id, repository: "example/repo"}} =
             Koba.Api.Actions.run("slow_draft", %{"slow_finding" => key})

    assert {:ok, %{new: false, plan: ^id}} =
             Koba.Api.Actions.run("slow_draft", %{"slow_finding" => key})

    assert [plan] = Repo.all(Koba.Planner.Plan)
    assert plan.source =~ "slow:example/repo:repeated_check:"

    assert {:error, "not_found", _} =
             Koba.Api.Actions.run("slow_draft", %{"slow_finding" => "slow:none:nothing"})
  end

  test "the proof shows the number before and after, and how many runs it has", %{conn: conn} do
    for number <- 1..5, do: run!(number, 10, 60)
    for number <- 6..10, do: run!(number, 1, 30)
    day = Date.add(Date.utc_today(), -5)

    {:ok, view, _} = live(conn, ~p"/slow")

    view
    |> form("#proof-form", %{repository: "example/repo", day: Date.to_iso8601(day), step: ""})
    |> render_submit()

    assert has_element?(view, "#proof-result [data-result=faster]", "Faster")
    assert has_element?(view, "#proof-result", "1 h 0 min in the middle of 5 runs")
    assert has_element?(view, "#proof-result", "30 min in the middle of 5 runs")

    view |> form("#proof-form", %{repository: "", day: "x", step: ""}) |> render_submit()
    assert has_element?(view, "#proof-error", "Select a repository")
    refute has_element?(view, "#proof-result")
  end
end
