defmodule Koba.RexLiveCheckTest do
  @moduledoc "The check of a Rex location and the workspace ID, for a workspace without a registry."
  use Koba.DataCase, async: false

  import Koba.AgentFixture
  alias Koba.Inspection.Live
  alias Koba.Work
  alias Koba.Work.{Attempts, RexScope}
  alias Koba.Workspaces.Registry

  setup do
    root = agents!()
    workspace = Path.join(root, "workspace")

    ticket = %{
      repository: "example/repo",
      number: 41,
      title: "Check",
      url: "https://example.test",
      work: [],
      parts: [],
      step: %{number: 3}
    }

    {:ok, run} = Work.start(ticket, %{"place" => "rex"})
    run = wait_for(run.id, & &1.session)
    wait_until(fn -> :sys.get_state(Work.Server).programs == %{} end)
    run = Work.update(run, mode: "steps", state: "working")
    {:ok, run} = RexScope.pin(run)
    fields = [state: "working", window: "w", block: run.block]
    {:ok, attempt} = Attempts.start(run, [], 2, "claude", fields)
    run = Work.update(run, RexScope.location(run, run.session, "w", run.block, attempt.id))
    File.write!(Path.join(root, "rex.log"), "")
    %{root: root, workspace: workspace, run: run}
  end

  test "#146 the check confirms the location of a run without a registry", c do
    refute File.exists?(Registry.path(c.workspace))
    windows!(c.root, ["w"])

    assert %{state: :confirmed, session: "present", tab: "present", pane: "running"} =
             Live.check(c.run)
  end

  test "#146 a location that is not the saved one makes no Rex call", c do
    windows!(c.root, ["w"])
    other = %{c.run | rex_scope: Map.put(c.run.rex_scope, "block", "block:other")}

    assert %{state: :unknown, session: "unknown", tab: "unknown", pane: "unknown"} =
             Live.check(other)

    assert read(c.root, "rex.log") == ""
  end

  test "#122 the import keeps the workspace ID that the runs have", c do
    root = %{"node" => "local", "name" => "main", "path" => c.workspace}
    config = %{"schema_version" => 1, "repositories" => [%{"repository" => "example/repo"}]}

    assert {:ok, %{workspace_id: id}} = Registry.preview_import(Registry.empty(), config, root)
    assert id == c.run.workspace_id
    assert id == c.run.rex_scope["workspace_id"]
  end
end
