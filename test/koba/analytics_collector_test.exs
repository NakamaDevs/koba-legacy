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

  test "#145 a fact has the tokens of its attempt, and an agent has the revision of its run", %{
    config: config
  } do
    t = ~U[2026-12-27 11:00:00Z]
    base = String.duplicate("a", 40)
    read = String.duplicate("b", 40)

    run =
      Koba.ApiFixture.run!(74, [mode: "steps"], [
        {7, "claude", "done", [started_at: t, finished_at: DateTime.add(t, 5)]},
        {1, "program", "done",
         [started_at: t, finished_at: DateTime.add(t, 5), proof: %{"commit" => base}]},
        {7, "claude", "done",
         [
           started_at: DateTime.add(t, 10),
           finished_at: DateTime.add(t, 20),
           tokens_in: 1200,
           tokens_out: 300
         ]},
        {10, "claude", "done",
         [
           started_at: DateTime.add(t, 30),
           finished_at: DateTime.add(t, 40),
           tokens_out: 7,
           proof: %{"review" => %{"commit" => read}}
         ]}
      ])

    [first, program, agent, review] = Attempts.list(run)
    start_supervised!({Collector, config: config, workspace: "synthetic", interval: 5})
    assert_receive :analytics_updated, 10_000
    assert {:ok, facts} = Analytics.export(config, @scope)
    fact = fn attempt -> Enum.find(facts, &(&1.attempt == attempt.id)) end

    # No program saw a commit before the first attempt, and it reported no tokens: the values are not known.
    assert %{tokens: nil, revision: nil} = fact.(first)
    assert %{tokens: nil, revision: ^base} = fact.(program)
    assert %{tokens: 1500, revision: ^base} = fact.(agent)
    assert %{tokens: 7, revision: ^read} = fact.(review)
    assert {:ready, %{tokens: %{sample: 2, total: 1507}}} = Collector.snapshot()
  end

  test "#145 a health read is apart from the facts, and a project without a read is not known", %{
    config: config
  } do
    pages = [
      %{repository: "example/app", address: "https://app.example/health", page: "p1"},
      %{repository: "example/app", address: "https://app.example/ready", page: "p2"},
      %{repository: "example/down", address: "https://down.example/health", page: "p3"}
    ]

    reader = fn
      "https://down.example/health" -> %{ok: false, status: 503, millis: 9}
      _address -> %{ok: true, status: 200, millis: 4}
    end

    options = [config: config, workspace: "synthetic", interval: 5]
    start_supervised!({Collector, options ++ [health: fn -> pages end, reader: reader]})
    assert_receive :analytics_updated, 10_000
    assert {:ready, %{sample: 0, health: [app, down]}} = Collector.snapshot()
    assert %{repository: "example/app", pages: 2, sample: 2, good: 2, healthy: true} = app
    assert %DateTime{} = app.first_at
    assert app.first_at == app.last_at
    assert %{repository: "example/down", sample: 1, good: 0, healthy: false} = down
    assert {:ok, []} = Analytics.export(config, @scope)
    {text, 0} = System.cmd(config.executable, ["-readonly", config.path, "-c", "FROM health"])
    refute text =~ "example/health"

    # A page that the project named later has no read. Koba does not say that the project is healthy.
    new = %{repository: "example/new", address: "https://new.example/health", page: "p4"}

    args = %{
      config: config,
      workspace: "synthetic",
      health: fn -> [new] end,
      reader: fn _address -> raise "No read is due" end,
      health_due: false
    }

    assert [%{repository: "example/new", sample: 0, healthy: nil, first_at: nil}] =
             Analytics.Health.sample(args, DateTime.utc_now(:second))
  end

  test "#122 a fact has the workspace ID of its run, and the rows of the old name change one time",
       %{
         config: config
       } do
    t = ~U[2026-12-27 11:00:00Z]
    done = [started_at: t, finished_at: DateTime.add(t, 6)]
    old = Koba.ApiFixture.run!(81, [mode: "steps"], [{7, "program", "done", done}])

    new =
      Koba.ApiFixture.run!(82, [mode: "steps", workspace_id: "ws-run"], [
        {7, "program", "done", done}
      ])

    [first] = Attempts.list(old)
    [second] = Attempts.list(new)

    # The file of a Koba from before the change: each row has the old name, also a repair and a health read.
    fact = fn run, attempt, more ->
      Map.merge(
        %{
          workspace: "ws-old",
          repository: "example/repo",
          number: run.number,
          run: run.id,
          attempt: attempt,
          step: 7,
          try: 1,
          state: "done",
          queued_at: DateTime.add(t, -4),
          started_at: t,
          finished_at: DateTime.add(t, 6),
          observed_at: DateTime.add(t, 7)
        },
        more
      )
    end

    gone = Ecto.UUID.generate()

    assert :ok =
             Analytics.record(config, [
               fact.(old, first.id, %{}),
               fact.(new, second.id, %{}),
               fact.(old, gone, %{}),
               # A row that the new ID already has is not made again.
               fact.(old, gone, %{workspace: "ws-root"})
             ])

    assert {:ok, []} = Analytics.Store.repairs(config, "ws-old")

    more =
      "INSERT INTO repairs (workspace, repository, origin, step, number, run, attempt, first_at, last_at, " <>
        "baseline_seconds, observed_seconds) VALUES ('ws-old','example/repo','program/headless',7,'81','r','a',1,2,10,25); " <>
        "CREATE TABLE health (workspace VARCHAR NOT NULL, repository VARCHAR NOT NULL, page VARCHAR NOT NULL, " <>
        "observed_at BIGINT NOT NULL, ok BOOLEAN NOT NULL, status INTEGER, millis BIGINT, " <>
        "PRIMARY KEY (workspace, repository, page, observed_at)); " <>
        "INSERT INTO health VALUES ('ws-old','example/repo','p1',5,TRUE,200,4);"

    assert {_, 0} = System.cmd(config.executable, [config.path, "-c", more])
    digest = &Koba.Workflow.Projection.digest({&1, "example/repo", "program/headless", 7})
    Repo.insert_all("analytics_repair_items", [%{repair_id: digest.("ws-old")}])

    spec = {Collector, config: config, workspace: "ws-root", legacy: "ws-old", interval: 5}
    start_supervised!(spec)
    assert_receive :analytics_updated, 10_000

    count = fn ->
      sql = "SELECT workspace, count(*) AS rows FROM facts GROUP BY 1 ORDER BY 1"
      {text, 0} = System.cmd(config.executable, ["-readonly", "-json", config.path, "-c", sql])
      for row <- Jason.decode!(text), do: {row["workspace"], row["rows"]}
    end

    # The summary still finds the old rows, and the queue time of an old row stays.
    assert {:ready, %{sample: 2, queue: %{sample: 2}, repairs: [repair]}} = Collector.snapshot()
    assert count.() == [{"ws-root", 2}, {"ws-run", 1}]

    assert {:ok, [%{attempt: attempt, queued_at: %DateTime{}}]} =
             Analytics.export(config, %{workspace: "ws-run"})

    assert attempt == second.id
    assert repair.id == digest.("ws-root")
    assert Repo.all(from l in "analytics_repair_items", select: l.repair_id) == [repair.id]

    {text, 0} =
      System.cmd(config.executable, ["-readonly", config.path, "-c", "FROM health"])

    assert text =~ "ws-root"
    refute text =~ "ws-old"

    # A replay makes no second row.
    stop_supervised!(Collector)
    start_supervised!(spec)
    assert_receive :analytics_updated, 10_000
    assert count.() == [{"ws-root", 2}, {"ws-run", 1}]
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
