defmodule Koba.PageTimesTest do
  @moduledoc "The page latency and the cost in the comparison with the period before (#132)."
  use KobaWeb.ConnCase, async: false

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias Koba.Repo
  alias Koba.Work.{Attempt, Metrics, PageTimes, Run}

  @now ~U[2026-06-30 12:00:00Z]

  defp run!(number, started_at, cost) do
    run =
      Repo.insert!(%Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: number,
        title: "Search",
        place: "headless",
        mode: "steps",
        state: "ended",
        clone: "/synthetic/repo",
        folder: ".worktrees/GH-#{number}",
        branch: "feat/GH-#{number}",
        started_at: started_at,
        changed_at: started_at,
        finished_at: started_at
      })

    Repo.insert!(%Attempt{
      run_id: run.id,
      position: 1,
      step: 20,
      attempt: 1,
      kind: "claude",
      state: "done",
      cost: cost,
      started_at: started_at,
      finished_at: started_at
    })
  end

  defp page(metrics) do
    assigns = %{metrics: metrics, service: %{current: nil}}

    rendered_to_string(~H"""
    <KobaWeb.StallComponents.numbers metrics={@metrics} service={@service} />
    """)
    |> LazyHTML.from_fragment()
  end

  defp text(page, id),
    do: page |> LazyHTML.query("##{id}") |> LazyHTML.text() |> String.replace(~r/\s+/, " ")

  test "without a record, the page says that the latency and the cost are not known" do
    metrics = Metrics.read(@now)
    assert %{page: nil, cost: nil} = metrics.now
    assert %{page: nil, cost: nil} = metrics.before

    page = page(metrics)
    assert text(page, "number-latency") =~ "not known Before: not known"
    assert text(page, "number-cost") =~ "not known Before: not known"
  end

  test "the comparison has the measured pages and the recorded cost of each period" do
    assert PageTimes.count(%{requests: 1, total_ms: 40, slowest_ms: 40}, 100) ==
             %{requests: 2, total_ms: 140, slowest_ms: 100}

    # The same day two times, as after two saves.
    :ok = PageTimes.add(~D[2026-06-29], %{requests: 2, total_ms: 140, slowest_ms: 100})
    :ok = PageTimes.add(~D[2026-06-29], %{requests: 2, total_ms: 60, slowest_ms: 30})
    :ok = PageTimes.add(~D[2026-05-20], %{requests: 1, total_ms: 300, slowest_ms: 300})
    run!("1", ~U[2026-06-20 10:00:00Z], 1.5)
    run!("2", ~U[2026-06-21 10:00:00Z], 2.5)
    run!("3", ~U[2026-05-15 10:00:00Z], 0.0)

    metrics = Metrics.read(@now)
    assert metrics.now.page == %{requests: 4, mean_ms: 50, slowest_ms: 100}
    assert metrics.before.page == %{requests: 1, mean_ms: 300, slowest_ms: 300}

    # The number has only the dollars that an API key pays, and no try here has such a record (#168).
    assert metrics.now.cost == nil
    assert metrics.now.use == "$4.00 at API prices, what pays: not known"
    # An attempt without a cost is no record of a cost of 0.
    assert metrics.before.cost == nil
    assert metrics.before.use == nil

    page = page(metrics)
    assert text(page, "number-latency") =~ "50 ms Slowest: 100 ms, 4 pages Before: 300 ms"
    # No look of the review said what pays, so the price of the API has its words (#168).
    assert text(page, "number-cost") =~
             "$4.00 at API prices, what pays: not known For each finished ticket: $2.00 at API prices, " <>
               "what pays: not known Before: not known"
  end

  test "the observer counts only a page", %{conn: _conn} do
    duration = System.convert_time_unit(25, :millisecond, :native)
    PageTimes.observe([], %{duration: duration}, %{plug: Phoenix.LiveView.Plug}, self())
    PageTimes.observe([], %{duration: duration}, %{plug: KobaWeb.ApiController}, self())
    assert_received {:page, 25}
    refute_received {:page, _}
  end
end
