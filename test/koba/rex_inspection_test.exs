defmodule Koba.RexInspectionTest do
  use Koba.DataCase, async: false
  import Koba.AgentFixture
  alias Koba.Work.{Attempt, Run}
  alias Koba.Workspaces.Registry
  alias Koba.Inspection.Rex, as: Inspection

  setup do
    root = agents!()
    binding = %{"node" => "local", "name" => "main", "path" => "/synthetic"}
    config = %{"schema_version" => 1, "repositories" => [%{"repository" => "example/app"}]}
    {:ok, registry, id} = Registry.import_legacy(Registry.empty(), config, binding)

    policy = %{
      "tracker_account" => "test",
      "allowed_actions" => ["read"],
      "instructions" => [],
      "budget" => nil,
      "model" => nil,
      "rex_target" => "local"
    }

    {:ok, registry, version} =
      Registry.configure(registry, id, [binding], config["repositories"], policy)

    run = %Run{
      id: "run",
      repository: "example/app",
      number: "7",
      place: "rex",
      mode: "steps",
      session: "session:1",
      server: nil
    }

    attempt = %Attempt{id: "attempt", run_id: "run", window: "w2", block: "block:t2"}

    %{
      root: root,
      registry: registry,
      scope: %{workspace_id: id, version: version, node: "local"},
      run: run,
      attempt: attempt
    }
  end

  test "K76-AC1 reads only tab and pane state from a fixture", c do
    windows!(c.root, ["w2"])

    assert {:ok, %{session: "present", tab: "present", pane: "running", verified: false}} =
             Inspection.probe(c.registry, c.scope, c.run, c.attempt)

    log = read(c.root, "rex.log")
    assert log =~ "window ls"
    assert log =~ "block call"
    refute log =~ "capture"
    refute log =~ "send"
  end

  test "K76-AC2 wrong ticket, scope and node make no Rex call", c do
    assert {:error, _} =
             Inspection.probe(c.registry, %{c.scope | node: "other"}, c.run, c.attempt)

    assert {:error, _} =
             Inspection.probe(c.registry, c.scope, c.run, %{c.attempt | run_id: "other"})

    assert {:error, _} =
             Inspection.probe(c.registry, c.scope, %{c.run | repository: "other/repo"}, c.attempt)

    refute File.exists?(Path.join(c.root, "rex.log"))
  end

  test "K76-AC1 missing, ended and unknown states stay distinct", c do
    windows!(c.root, [])

    assert {:ok, %{session: "present", tab: "missing", pane: "unknown"}} =
             Inspection.probe(c.registry, c.scope, c.run, c.attempt)

    windows!(c.root, ["w2"])
    File.write!(Path.join(c.root, "ended"), "")

    assert {:ok, %{tab: "present", pane: "ended"}} =
             Inspection.probe(c.registry, c.scope, c.run, c.attempt)

    File.write!(Path.join(c.root, "windows.json"), "bad")

    assert {:ok, %{session: "unknown", tab: "unknown", pane: "unknown"}} =
             Inspection.probe(c.registry, c.scope, c.run, c.attempt)
  end

  test "K76-AC1 the demo is synthetic and does not call Rex" do
    import ExUnit.CaptureIO
    output = capture_io(fn -> Mix.Tasks.Koba.RexInspection.run(["--demo"]) end)

    assert {:ok,
            %{"synthetic" => true, "inspection" => %{"verified" => false, "pane" => "running"}}} =
             Jason.decode(String.trim(output))
  end
end
