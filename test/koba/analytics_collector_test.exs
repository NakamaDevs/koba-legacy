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

  test "#145 a fact has the resource peaks, the test duration and the host class of its attempt",
       %{config: config} do
    t = ~U[2026-12-27 11:00:00Z]
    checks = [%{"name" => "verify:test", "status" => 0, "attempt" => 1, "seconds" => 40}]

    programs = [
      %{"program" => "mise run verify:related", "seconds" => 42, "checks" => checks},
      %{"program" => "git status", "seconds" => 3, "checks" => []}
    ]

    run =
      Koba.ApiFixture.run!(73, [mode: "steps"], [
        {9, "program", "done",
         [started_at: t, finished_at: DateTime.add(t, 50), proof: %{"programs" => programs}]},
        {10, "claude", "done",
         [started_at: DateTime.add(t, 60), finished_at: DateTime.add(t, 70)]}
      ])

    [measured, plain] = Attempts.list(run)

    Koba.Repo.insert!(%Koba.Work.WorkloadSample{
      attempt_id: measured.id,
      step: 9,
      kind: "program",
      seconds: 50,
      memory: 700,
      disk: 30,
      at: DateTime.add(t, 50)
    })

    start_supervised!({Collector, config: config, workspace: "synthetic", interval: 5})
    assert_receive :analytics_updated, 10_000
    assert {:ok, facts} = Analytics.export(config, @scope)
    {_family, system} = :os.type()
    host = "local/#{system}"

    assert %{peak_memory_mib: 700, peak_disk_mib: 30, test_seconds: 42, host_class: ^host} =
             Enum.find(facts, &(&1.attempt == measured.id))

    # Koba has no measurement for this attempt, so the values are not known. They are not 0.
    assert %{peak_memory_mib: nil, peak_disk_mib: nil, test_seconds: nil, host_class: ^host} =
             Enum.find(facts, &(&1.attempt == plain.id))
  end

  test "#145 a file of an older Koba keeps its rows and gets the new fields", %{config: config} do
    old =
      "CREATE TABLE facts (workspace VARCHAR NOT NULL, repository VARCHAR NOT NULL, number VARCHAR NOT NULL, " <>
        "run VARCHAR NOT NULL, attempt VARCHAR NOT NULL, step INTEGER NOT NULL, attempt_number INTEGER NOT NULL, " <>
        "state VARCHAR NOT NULL, queued_at BIGINT, started_at BIGINT, finished_at BIGINT, observed_at BIGINT NOT NULL, " <>
        "origin VARCHAR, revision VARCHAR, cost_micros BIGINT, tokens BIGINT, " <>
        "PRIMARY KEY (workspace, repository, number, run, attempt)); " <>
        "INSERT INTO facts VALUES ('synthetic','example/app','7','r1','a1',9,1,'done',NULL,100,160,200,NULL,NULL,NULL,55);"

    assert {_, 0} = System.cmd(config.executable, [config.path, "-c", old])
    assert :ok = Analytics.Store.prepare(config)
    assert {:ok, [fact]} = Analytics.export(config, @scope)
    assert %{attempt: "a1", tokens: 55, peak_memory_mib: nil, test_seconds: nil} = fact
    assert %{peak_disk_mib: nil, host_class: nil} = fact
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
