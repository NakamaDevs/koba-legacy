defmodule Koba.S119RepairSourceTest do
  use Koba.DataCase, async: false

  alias Koba.Analytics.Collector
  alias Koba.Planner.{Item, Plan}

  setup do
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    Collector.subscribe()
    root = Path.join(System.tmp_dir!(), "koba-repair-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)

    file = Path.join(root, "koba.json")

    File.write!(
      file,
      Jason.encode!(%{
        "schema_version" => 1,
        "repositories" => [%{"repository" => "example/repo"}]
      })
    )

    :ok = Koba.Workspace.read_config(file)

    config = %{
      path: Path.join(root, "facts.duckdb"),
      executable:
        System.get_env("KOBA_DUCKDB") || System.find_executable("duckdb") ||
          raise("Run mise install for DuckDB"),
      timeout: 10_000
    }

    %{spec: {Collector, config: config, workspace: "synthetic", interval: 5}}
  end

  defp run(number, duration, step \\ 9, options \\ []) do
    started =
      if number > 10,
        do: DateTime.add(DateTime.utc_now(:second), -duration),
        else: DateTime.add(~U[2026-01-01 00:00:00Z], number * 100)

    fields = [
      started_at: started,
      finished_at: DateTime.add(started, duration),
      proof: %{"commit" => String.duplicate("a", 40)}
    ]

    Koba.ApiFixture.run!(step * 100 + number, [mode: "steps"] ++ options, [
      {step, "program", "done", fields}
    ])
  end

  defp repairs do
    assert_receive :analytics_updated, 10_000
    assert {:ready, %{repairs: repairs}} = Collector.snapshot()
    repairs
  end

  test "K68-AC5 a superseded source creates no draft, and a new source can", %{spec: spec} do
    {_, options} = spec
    file = Path.join(Path.dirname(options[:config].path), "koba.json")
    known = File.read!(file)
    File.write!(file, String.replace(known, "example/repo", "example/other"))
    :ok = Koba.Workspace.read_config(file)
    for i <- 1..5, do: run(i, 10)
    for i <- 6..9, do: run(i, 25)
    source = run(10, 25)
    start_supervised!(spec)
    assert [%{number: "910", item_state: "outside_workspace"}] = repairs()

    :ok = Koba.Work.Attempts.go_back(source, 9)
    Koba.Work.save(source, state: "working")
    File.write!(file, known)
    :ok = Koba.Workspace.read_config(file)
    Koba.Work.broadcast()
    assert [%{status: "superseded", item_id: nil, item_state: "closed"}] = repairs()
    assert Repo.aggregate(Item, :count) == 0

    latest = run(11, 25)
    [attempt] = Koba.Work.Attempts.list(latest)
    Koba.Work.broadcast()

    assert [%{number: "911", status: "open", item_state: "draft", plan_id: plan_id} = repair] =
             repairs()

    assert repair.attempt == attempt.id
    plan = Repo.get!(Plan, plan_id)
    assert plan.repository == "example/repo"
    assert plan.message =~ "#911"
    assert plan.message =~ attempt.id
    assert plan.message =~ String.duplicate("a", 40)

    # A linked repair keeps its first comparison, also when its source is superseded later.
    :ok = Koba.Work.Attempts.go_back(latest, 9)
    Koba.Work.save(latest, state: "working")
    run(12, 25)
    Koba.Work.broadcast()
    assert [%{number: "911", status: "open", item_state: "draft"}] = repairs()
    assert Repo.aggregate(Item, :count) == 1
  end

  test "K68-AC4 a locked file keeps the last sample, and a later read has no duplicates", %{
    spec: {Collector, options} = spec
  } do
    for i <- 1..3, do: run(i, 10)
    start_supervised!(spec)
    assert [] = repairs()
    lock = {{Koba.Analytics.Process, options[:config].path}, self()}
    assert :global.set_lock(lock, [node()], 0)
    run(4, 10)
    Koba.Work.broadcast()
    assert_receive :analytics_updated, 10_000
    assert {:stale, %{sample: 3}} = Collector.snapshot()
    :global.del_lock(lock, [node()])
    stop_supervised!(Collector)
    start_supervised!(spec)
    assert [] = repairs()
    assert {:ready, %{sample: 4}} = Collector.snapshot()
  end
end
