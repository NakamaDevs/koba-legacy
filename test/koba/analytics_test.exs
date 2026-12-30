defmodule Koba.AnalyticsTest do
  use ExUnit.Case, async: true

  alias Koba.Analytics

  setup do
    root = Path.join(System.tmp_dir!(), "koba-analytics-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)

    executable =
      System.get_env("KOBA_DUCKDB") || System.find_executable("duckdb") ||
        raise "Run mise install for DuckDB"

    %{config: %{path: Path.join(root, "facts.duckdb"), executable: executable, timeout: 10_000}}
  end

  defp fact(changes \\ %{}) do
    Map.merge(
      %{
        workspace: "workspace",
        repository: "example/repo",
        number: "7",
        run: "run",
        attempt: "a",
        step: 7,
        try: 1,
        state: "done",
        queued_at: ~U[2026-01-01 00:00:00Z],
        started_at: ~U[2026-01-01 00:00:10Z],
        finished_at: ~U[2026-01-01 00:00:30Z],
        observed_at: ~U[2026-01-01 00:00:40Z]
      },
      changes
    )
  end

  test "K68-AC1 replay is idempotent and older or open facts cannot replace a result", %{
    config: config
  } do
    assert :ok = Analytics.record(config, [fact()])

    assert :ok =
             Analytics.record(config, [
               fact(),
               fact(%{state: "working", finished_at: nil, observed_at: ~U[2026-01-01 00:00:50Z]})
             ])

    assert :ok =
             Analytics.record(config, [
               fact(%{state: "failed", observed_at: ~U[2026-01-01 00:00:20Z]}),
               fact(%{state: "failed", observed_at: ~U[2026-01-01 00:00:40Z]})
             ])

    assert {:ok, [saved]} = Analytics.export(config, %{workspace: "workspace"})
    assert saved.state == "done"
    assert saved.finished_at == ~U[2026-01-01 00:00:30Z]
  end

  test "K68-AC2 summaries separate scopes, times, retries and missing values", %{config: config} do
    facts = [
      fact(),
      fact(%{attempt: "b", try: 2, state: "failed", queued_at: nil, finished_at: nil}),
      fact(%{workspace: "other", attempt: "c"})
    ]

    assert :ok = Analytics.record(config, facts)

    assert {:ok, result} =
             Analytics.summary(config, %{workspace: "workspace", repository: "example/repo"})

    assert %{sample: 2, failures: 1, retries: 1, open: 1, open_fraction: 0.5} = result
    assert %{sample: 1, p50: 20.0} = result.duration
    assert %{sample: 1, p50: 10.0} = result.queue
    assert [%{step: 7, sample: 2}] = result.steps
    assert result.first_at == ~U[2026-01-01 00:00:10Z]
    assert result.observed_at == ~U[2026-01-01 00:00:40Z]
  end

  test "#190 a summary has the failure rate and the observation window of each metric", %{
    config: config
  } do
    facts = [
      fact(),
      fact(%{
        attempt: "b",
        state: "failed",
        queued_at: nil,
        finished_at: ~U[2026-01-02 00:00:00Z]
      }),
      fact(%{attempt: "c", state: "working", queued_at: nil, finished_at: nil})
    ]

    assert :ok = Analytics.record(config, facts)
    assert {:ok, result} = Analytics.summary(config, %{workspace: "workspace"})

    # The open attempt has no result, so the rate is 1 of 2.
    assert %{sample: 3, failures: 1, ended: 2, failure_rate: 0.5} = result
    assert [%{step: 7, failure_rate: 0.5}] = result.steps
    assert result.first_at == ~U[2026-01-01 00:00:10Z]
    assert result.last_at == ~U[2026-01-02 00:00:00Z]

    assert %{sample: 2, first_at: ~U[2026-01-01 00:00:30Z], last_at: ~U[2026-01-02 00:00:00Z]} =
             result.duration

    assert %{sample: 1, first_at: ~U[2026-01-01 00:00:30Z], last_at: ~U[2026-01-01 00:00:30Z]} =
             result.queue

    assert %{sample: 0, first_at: nil, last_at: nil} = result.tokens
  end

  test "K68-AC3 import validates scope and rejects SQL as data", %{config: config} do
    other = %{config | path: config.path <> ".other"}
    dangerous = fact(%{repository: "example/repo'; DROP TABLE facts; --"})
    assert :ok = Analytics.record(config, [dangerous])
    assert {:ok, [saved]} = Analytics.export(config, %{workspace: "workspace"})
    assert saved.repository == dangerous.repository
    assert {:error, :invalid} = Analytics.import(other, %{workspace: "other"}, [saved])
    assert :ok = Analytics.import(other, %{workspace: "workspace"}, [saved])
    assert :ok = Analytics.import(other, %{workspace: "workspace"}, [saved])
    assert {:ok, %{sample: 1}} = Analytics.summary(other, %{workspace: "workspace"})
  end

  test "K68-AC4 missing engine, missing file, and bad fields are distinct", %{config: config} do
    assert {:error, :not_found} = Analytics.summary(config, %{workspace: "workspace"})

    assert {:error, :unavailable} =
             Analytics.record(%{config | executable: "/missing/duckdb"}, [fact()])

    assert {:error, :invalid} = Analytics.record(config, [Map.put(fact(), :prompt, "secret")])
    assert {:error, :invalid} = Analytics.record(config, [fact(%{step: -1})])
  end

  test "K68-AC4 a slow executable is stopped at the time limit", %{config: config} do
    executable = config.path <> ".slow"
    pidfile = config.path <> ".pid"
    File.write!(executable, "#!/bin/sh\necho $$ > '#{pidfile}'\nexec /bin/sleep 10\n")
    File.chmod!(executable, 0o700)
    started = System.monotonic_time(:millisecond)

    assert {:error, :timeout} =
             Analytics.record(%{config | executable: executable, timeout: 300}, [fact()])

    assert System.monotonic_time(:millisecond) - started < 3_000
    pid = File.read!(pidfile) |> String.trim()
    assert {_, status} = System.cmd("/bin/kill", ["-0", pid], stderr_to_stdout: true)
    assert status != 0
  end

  test "K68-AC4 a locked database returns busy", %{config: config} do
    assert :ok = Analytics.record(config, [fact()])

    port =
      Koba.Program.open({:spawn_executable, config.executable}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: ["-no-agent", "-init", "/dev/null", "-csv", config.path]
      ])

    on_exit(fn -> if Port.info(port), do: Port.close(port) end)
    true = Port.command(port, "BEGIN; UPDATE facts SET state=state; SELECT 'LOCKED';\n")
    assert_receive {^port, {:data, output}}, 5_000
    assert output =~ "LOCKED"
    assert {:error, :busy} = Analytics.record(config, [fact()])
  end

  test "K68-AC2 an empty sample has zero counts and no percentiles", %{config: config} do
    assert :ok = Analytics.record(config, [])

    assert {:ok, %{sample: 0, open: 0, first_at: nil, duration: %{sample: 0, p50: nil}}} =
             Analytics.summary(config, %{workspace: "workspace"})
  end

  test "K68-AC3 the Mix task exports and imports typed JSON", %{config: config} do
    import ExUnit.CaptureIO

    args = [
      "--database",
      config.path,
      "--executable",
      config.executable,
      "--workspace",
      "workspace"
    ]

    input = Jason.encode!([fact()])

    assert capture_io(input, fn -> Mix.Tasks.Koba.Analytics.run(["import" | args]) end) =~
             "Imported"

    output = capture_io(fn -> Mix.Tasks.Koba.Analytics.run(["export" | args]) end)

    assert {:ok, [%{"attempt" => "a", "observed_at" => "2026-01-01T00:00:40Z"}]} =
             Jason.decode(String.trim(output))
  end

  test "K68-AC3 exports bounded pages without duplicate attempts", %{config: config} do
    assert :ok = Analytics.record(config, [fact(), fact(%{attempt: "b"}), fact(%{attempt: "c"})])

    assert {:ok, %{facts: [first, second], next: cursor}} =
             Analytics.export_page(config, %{workspace: "workspace"}, nil, 2)

    assert [first.attempt, second.attempt] == ["a", "b"]

    assert {:ok, %{facts: [%{attempt: "c"}], next: nil}} =
             Analytics.export_page(config, %{workspace: "workspace"}, cursor, 2)

    assert {:error, :invalid} =
             Analytics.export_page(config, %{workspace: "workspace"}, ["unsafe"], 2)
  end

  test "#148 a shim of mise in the PATH gives the real program, and a fact is written", %{
    config: config
  } do
    root = Path.dirname(config.path)
    File.mkdir_p!(Path.join(root, "shims"))
    mise = Path.join(root, "mise")

    File.write!(
      mise,
      "#!/bin/sh\n[ \"$1 $2\" = \"which duckdb\" ] && echo '#{config.executable}' && exit 0\nexit 1\n"
    )

    File.chmod!(mise, 0o700)
    shim = Path.join(root, "shims/duckdb")
    File.ln_s!("../mise", shim)
    env = %{"PATH" => Path.dirname(shim)}

    # The closed process of the store gives no settings to the shim, so the shim cannot write.
    assert {:error, :database} = Analytics.record(%{config | executable: shim}, [fact()])

    assert Analytics.executable(env) == config.executable
    assert :ok = Analytics.record(%{config | executable: Analytics.executable(env)}, [fact()])
    assert {:ok, %{sample: 1}} = Analytics.summary(config, %{workspace: "workspace"})

    assert Analytics.executable(Map.put(env, "KOBA_DUCKDB", "/set/duckdb")) == "/set/duckdb"
    assert Analytics.executable(%{"PATH" => root}) == nil
  end

  test "K68-AC4 one local process holds each database", %{config: config} do
    lock = {{Koba.Analytics.Process, config.path}, self()}
    assert :global.set_lock(lock, [node()], 0)

    try do
      task = Task.async(fn -> Analytics.record(config, [fact()]) end)
      assert Task.await(task) == {:error, :busy}
    after
      :global.del_lock(lock, [node()])
    end

    assert :ok = Analytics.record(config, [fact()])
  end
end
