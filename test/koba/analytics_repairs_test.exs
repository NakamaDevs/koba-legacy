defmodule Koba.Analytics.RepairsTest do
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

  test "K68-AC5 a measured regression creates one repair, survives restart and closes on five new controls",
       %{spec: spec} do
    for i <- 1..5, do: run(i, 10)
    for i <- 6..10, do: run(i, 25)
    start_supervised!(spec)
    assert [repair] = repairs()

    assert %{
             repository: "example/repo",
             origin: "program/headless",
             step: 9,
             status: "open",
             baseline_seconds: 10,
             observed_seconds: 25,
             sample: 5
           } = repair

    assert repair.complaint =~ "25"
    assert repair.complaint =~ "10"
    assert repair.id =~ ~r/\A[0-9a-f]{64}\z/
    assert repair.number == "910"
    assert repair.revision == String.duplicate("a", 40)
    stop_supervised!(Collector)
    start_supervised!(spec)
    assert [^repair] = repairs()
    for i <- 11..14, do: run(i, 10)
    Koba.Work.broadcast()
    assert [^repair] = repairs()
    run(15, 10)
    Koba.Work.broadcast()
    assert [%{id: id, status: "resolved", control_seconds: 10}] = repairs()
    assert id == repair.id
    stop_supervised!(Collector)
    start_supervised!(spec)
    assert [%{id: ^id, status: "resolved"}] = repairs()
  end

  test "#145 a repair from before the facts had a revision gets the revision of its attempt", %{
    spec: {_, settings} = spec
  } do
    config = settings[:config]
    for i <- 1..5, do: run(i, 10)
    for i <- 6..10, do: run(i, 25)
    start_supervised!(spec)
    assert [%{revision: revision, attempt: attempt}] = repairs()
    assert revision == String.duplicate("a", 40)
    stop_supervised!(Collector)

    sql = "UPDATE repairs SET revision = NULL"
    assert {_, 0} = System.cmd(config.executable, [config.path, "-c", sql])
    start_supervised!(spec)
    assert [%{revision: ^revision, attempt: ^attempt}] = repairs()
  end

  test "a single slow sample and mixed stages, places or repositories cannot create work", %{
    spec: spec
  } do
    for i <- 1..9, do: run(i, 10)
    run(10, 90)
    for i <- 11..15, do: run(i, 30, 7)
    for i <- 16..20, do: run(i, 30, 9, place: "rex")
    for i <- 21..25, do: run(i, 30, 9, repository: "example/other")
    start_supervised!(spec)
    assert [] == repairs()
  end

  test "K68-AC5 a repair creates one local draft, survives replay and respects deletion", %{
    spec: spec
  } do
    for i <- 1..10, do: run(i, if(i <= 5, do: 10, else: 25))
    start_supervised!(spec)
    assert [%{id: id, item_id: item_id, plan_id: plan_id, item_state: "draft"}] = repairs()

    assert [%Plan{id: ^plan_id, state: "ready", repository: "example/repo", items: [item]}] =
             Koba.Planner.plans(["example/repo"])

    assert %Item{id: ^item_id, state: "draft", number: nil, target: nil} = item
    assert item.title =~ "step 9"
    assert item.spec =~ "five"
    refute item.spec =~ "25 seconds"

    assert :ok =
             Koba.Planner.edit(
               item,
               %{"title" => "Owner edit", "spec" => "Keep", "plan" => "Keep"},
               []
             )

    stop_supervised!(Collector)
    start_supervised!(spec)
    assert [%{id: ^id, item_id: ^item_id}] = repairs()
    assert Koba.Planner.item(item_id).title == "Owner edit"
    assert Repo.aggregate(Item, :count) == 1
    assert :ok = Koba.Planner.drop(Koba.Planner.item(item_id))
    Koba.Work.broadcast()
    assert [%{id: ^id, item_id: nil, item_state: "removed"}] = repairs()
    assert Repo.aggregate(Item, :count) == 0
  end

  test "K68-AC5 an unrelated repository cannot create a local draft", %{spec: spec} do
    for i <- 1..10, do: run(i, if(i <= 5, do: 10, else: 25), 9, repository: "example/other")
    start_supervised!(spec)
    assert [%{item_id: nil, item_state: "outside_workspace"}] = repairs()
    assert Repo.aggregate(Item, :count) == 0
  end

  test "K68-AC5 concurrent claims share a single draft and a failed claim leaves no link", %{
    spec: spec
  } do
    for i <- 1..10, do: run(i, if(i <= 5, do: 10, else: 25))
    {Collector, options} = spec
    start_supervised!({Collector, Keyword.put(options, :workspace, "control")})
    assert [repair] = repairs()
    stop_supervised!(Collector)

    # A different workspace has its own claim, even for identical test values.
    start_supervised!(spec)
    assert [second] = repairs()
    assert second.id != repair.id
    assert second.item_id != repair.item_id
    assert Repo.aggregate(Item, :count) == 2
    stop_supervised!(Collector)

    id = String.duplicate("b", 64)
    candidate = %{repair | id: id}

    assert [%{item_state: "unavailable"}] =
             Koba.Analytics.Repairs.link([Map.delete(candidate, :origin)])

    assert Repo.aggregate(Plan, :count) == 2

    links =
      1..4
      |> Task.async_stream(fn _ -> Koba.Analytics.Repairs.link([candidate]) end,
        max_concurrency: 2
      )
      |> Enum.map(fn {:ok, [item]} -> item.item_id end)

    assert [item_id] = Enum.uniq(links)
    assert is_integer(item_id)
    assert Repo.aggregate(Item, :count) == 3
  end

  test "K68-AC5 a superseded result cannot trigger a regression after the first sample", %{
    spec: spec
  } do
    for i <- 1..5, do: run(i, 10)
    old = run(6, 25)
    for i <- 7..9, do: run(i, 25)
    start_supervised!(spec)
    assert [] == repairs()

    :ok = Koba.Work.Attempts.go_back(old, 9)
    Koba.Work.save(old, state: "working")
    run(11, 25)
    Koba.Work.broadcast()
    assert [] == repairs()
    assert Repo.aggregate(Item, :count) == 0
  end

  test "K68-AC5 the collector can invalidate a sample in the same second", %{spec: {_, settings}} do
    config = settings[:config]
    now = ~U[2026-01-01 02:00:00Z]

    facts =
      for i <- 1..10 do
        t = DateTime.add(now, -1500 + i * 100)

        %{
          workspace: "synthetic",
          repository: "example/repo",
          number: "7",
          run: "run-#{i}",
          attempt: "attempt-#{i}",
          step: 9,
          try: 1,
          state: "done",
          queued_at: nil,
          started_at: t,
          finished_at: DateTime.add(t, if(i <= 5, do: 10, else: 25)),
          observed_at: now,
          origin: "program/headless",
          revision: String.duplicate("a", 40)
        }
      end

    assert :ok = Koba.Analytics.collect(config, facts)
    assert :ok = Koba.Analytics.collect(config, [%{hd(facts) | origin: nil}])
    assert {:ok, []} = Koba.Analytics.Store.repairs(config, "synthetic")
  end

  test "K68-AC6 separate test stages can regress and recover independently", %{spec: spec} do
    for step <- [7, 9, 13, 14, 15], i <- 1..10, do: run(i, if(i <= 5, do: 5, else: 15), step)
    start_supervised!(spec)
    assert Enum.map(repairs(), & &1.step) == [7, 9, 13, 14]
    for i <- 11..15, do: run(i, 5, 13)
    Koba.Work.broadcast()

    assert Enum.map(repairs(), &{&1.step, &1.status}) == [
             {7, "open"},
             {9, "open"},
             {14, "open"},
             {13, "resolved"}
           ]
  end

  test "cold starts, superseded attempts and imports cannot open a repair", %{spec: spec} do
    for i <- 1..5, do: run(i, 10)

    for i <- 6..10 do
      attempt = run(i, 25) |> Koba.Work.Attempts.list() |> hd()
      fields = if i == 6, do: [old: true], else: [proof: %{"cold_start" => true}]
      Koba.Work.Attempts.update(attempt, fields)
    end

    start_supervised!(spec)
    assert [] == repairs()
    {Collector, options} = spec
    config = options[:config]
    scope = %{workspace: "synthetic"}
    assert {:ok, facts} = Koba.Analytics.export(config, scope)
    imports = Enum.map(facts, &%{&1 | repository: "example/import"})
    assert :ok = Koba.Analytics.import(config, scope, imports)
    Koba.Work.broadcast()
    assert [] == repairs()
  end

  test "a recurring cause stops after the same repair and retains the control", %{spec: spec} do
    for i <- 1..5, do: run(i, 10)
    for i <- 6..10, do: run(i, 25)
    start_supervised!(spec)
    assert [%{id: id}] = repairs()

    for i <- 11..15 do
      attempt = run(i, 10) |> Koba.Work.Attempts.list() |> hd()
      t = DateTime.add(DateTime.utc_now(:second), -100)
      Koba.Work.Attempts.update(attempt, started_at: t, finished_at: DateTime.add(t, 10))
    end

    stop_supervised!(Collector)
    start_supervised!(spec)
    assert [%{id: ^id, status: "resolved"}] = repairs()

    for i <- 16..20, do: run(i, 25)
    Koba.Work.broadcast()
    assert [%{id: ^id, status: "repeated", control_seconds: 10}] = repairs()
  end
end
