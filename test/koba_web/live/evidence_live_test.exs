defmodule KobaWeb.EvidenceLiveTest do
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Koba.ApiFixture
  alias Koba.Api.Pages
  alias Koba.Work.Attempts

  @path "/tickets/example/repo/1"

  setup do
    start_supervised!(Koba.Jido)
    observe!([issue(1), issue(2)])
    :ok
  end

  test "K62-AC2 K64-AC1 K64-AC3 open a previous run or a previous attempt", %{conn: conn} do
    earlier =
      run!(1, [mode: "steps", state: "stopped", finished_at: DateTime.utc_now(:second)], [
        {3, "claude", "done", said("Read the spec")}
      ])

    run =
      run!(1, [mode: "steps"], [
        {9, "program", "failed", [proof: %{"status" => 1}]},
        {9, "fix", "done", said("Fixed an import")},
        {9, "program", "done", [proof: %{"status" => 0}]}
      ])

    [a, b, c] = Attempts.list(run)
    [d] = Attempts.list(earlier)
    {:ok, view, _} = live(conn, @path)
    assert has_element?(view, "#evidence #timeline-#{d.id}")
    assert has_element?(view, "#timeline-#{a.id}[data-state=failed]")
    view |> element("#open-#{b.id}") |> render_click()
    assert has_element?(view, "#timeline-#{b.id}[aria-current=step]")
    assert has_element?(view, "#result-#{b.id}")
    assert has_element?(view, "#timeline-#{b.id}", "Fixed an import")
    view |> element("#evidence-newer") |> render_click()
    assert has_element?(view, "#timeline-#{c.id}[aria-current=step]")
    view |> element("#evidence-older") |> render_click()
    assert has_element?(view, "#timeline-#{b.id}[aria-current=step]")
    view |> element("#evidence-failures") |> render_click()
    assert has_element?(view, "#timeline-#{a.id}")
    refute has_element?(view, "#timeline-#{b.id}")
    {:ok, deep, _} = live(conn, @path <> "?run=#{earlier.id}&attempt=#{d.id}")
    assert has_element?(deep, "#timeline-#{d.id}[aria-current=step]")
  end

  test "K64-AC3 a tracker observation does not certify any step", %{conn: conn} do
    {:ok, view, _} = live(conn, @path)
    assert has_element?(view, "#evidence #tracker-observation")
    assert has_element?(view, "#evidence #no-results")
    refute has_element?(view, "#steps li .lucide-check")
  end

  test "K64-AC4 K62-AC2 the API and deep links are scoped to the ticket", %{conn: conn} do
    another = run!(2, [mode: "steps"], [{3, "claude", "done", said("Other ticket")}])
    [foreign] = Attempts.list(another)

    run!(1, [mode: "steps"], [
      {7, "program", "failed",
       [proof: %{"output" => "private output", "status" => 22}, prompt: "private prompt"]}
    ])

    {:ok, view, _} = live(conn, @path <> "?run=#{another.id}&attempt=#{foreign.id}")
    refute has_element?(view, "#timeline-#{foreign.id}")
    assert has_element?(view, "#evidence-unavailable")

    assert {:ok, answer} =
             Pages.read(%{
               "name" => "ticket",
               "repository" => "example/repo",
               "number" => 1,
               "part" => "history"
             })

    json = Jason.encode!(answer)
    refute json =~ "private"
    refute json =~ foreign.id
    assert [%{"step" => 7, "state" => "failed"}] = Jason.decode!(json)["parts"]["history"]
  end
end
