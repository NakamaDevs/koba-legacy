defmodule Koba.Analytics.CollectorTest do
  use Koba.DataCase, async: false

  alias Koba.Analytics
  alias Koba.Analytics.Collector
  alias Koba.Work.Attempts

  setup {Koba.FolderFixture, :folder}

  setup %{tmp_dir: root} do
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    Collector.subscribe()

    config = %{
      path: Path.join(root, "facts.duckdb"),
      executable: System.get_env("KOBA_DUCKDB") || System.find_executable("duckdb"),
      timeout: 10_000
    }

    %{config: config}
  end

  @scope %{workspace: "synthetic"}

  test "K68-AC2 replays attempts across a restart and keeps queue times without copying prompts",
       %{config: config} do
    t = ~U[2026-12-27 11:00:00Z]

    run =
      Koba.ApiFixture.run!(72, [mode: "steps"], [
        {7, "program", "failed",
         [started_at: t, finished_at: DateTime.add(t, 6), prompt: "omit this text"]},
        {7, "program", "working", [started_at: DateTime.add(t, 16)]}
      ])

    [_, attempt] = Attempts.list(run)
    spec = {Collector, config: config, workspace: "synthetic", interval: 5, batch: 1}
    start_supervised!(spec)
    assert_receive :analytics_updated, 10_000
    assert {:ready, %{sample: 2, failures: 1, retries: 1, open: 1}} = Collector.snapshot()

    assert :ok = Collector.admitted(run, attempt, DateTime.add(t, 10))
    Attempts.update(attempt, state: "done", finished_at: DateTime.add(t, 20))
    Koba.Work.broadcast()
    assert_receive :analytics_updated, 10_000

    assert {:ready, %{queue: %{sample: 1, p50: 6.0}, duration: %{sample: 2, p50: 5.0}, open: 0}} =
             Collector.snapshot()

    stop_supervised!(Collector)
    start_supervised!(spec)
    assert_receive :analytics_updated, 10_000
    assert {:ready, %{queue: %{sample: 1}, sample: 2}} = Collector.snapshot()
    assert {:ok, facts} = Analytics.export(config, @scope)
    refute inspect(facts) =~ "omit this text"
  end

  test "K68-AC4 distinguishes an empty sample from a stale sample", %{config: config} do
    start_supervised!({Collector, config: config, workspace: "synthetic", interval: 5})
    assert_receive :analytics_updated, 10_000
    assert {:ready, %{sample: 0}} = Collector.snapshot()
    File.write!(config.path, "bad file")
    Koba.Work.broadcast()
    assert_receive :analytics_updated, 10_000
    assert {:stale, %{sample: 0}} = Collector.snapshot()
  end

  test "K68-AC4 a missing program cannot hold a step", %{config: config} do
    assert :unavailable == Collector.snapshot()

    start_supervised!(
      {Collector,
       config: %{config | executable: "/does-not-exist"}, workspace: "synthetic", interval: 5}
    )

    assert_receive :analytics_updated, 2_000
    assert :unavailable == Collector.snapshot()
    assert :ok = Collector.admitted(%{}, %{}, nil)
  end
end
