defmodule Koba.RexScopeTest do
  use Koba.DataCase, async: false

  import Koba.AgentFixture
  alias Koba.Work
  alias Koba.Work.{Attempts, RexScope, Runner}
  alias Koba.Workspaces.Registry

  setup do
    root = agents!()
    %{root: root, workspace: Path.join(root, "workspace")}
  end

  defp ticket do
    %{
      repository: "example/repo",
      number: 41,
      title: "Check the result",
      url: "https://example.test/41",
      work: [],
      parts: [],
      step: %{number: 3}
    }
  end

  defp register(root, actions, repository \\ "example/repo") do
    path = Registry.path(root)
    File.mkdir_p!(Path.dirname(path))
    File.chmod!(Path.dirname(path), 0o700)
    binding = %{"node" => "local", "name" => "main", "path" => root}

    config = %{
      "schema_version" => 1,
      "repositories" => [%{"repository" => repository, "path" => "repo"}]
    }

    {:ok, registry, id} = Registry.import_legacy(Registry.empty(), config, binding)

    policy = %{
      "allowed_actions" => actions,
      "tracker_account" => nil,
      "instructions" => [],
      "model" => nil,
      "budget" => nil,
      "rex_target" => "local"
    }

    {:ok, registry, version} =
      Registry.configure(registry, id, [binding], config["repositories"], policy)

    :ok = Registry.save(path, registry)
    {id, version}
  end

  defp start! do
    {:ok, run} = Work.start(ticket(), %{"place" => "rex"})
    run = wait_for(run.id, & &1.session)
    wait_until(fn -> :sys.get_state(Work.Server).programs == %{} end)
    run
  end

  test "K76-AC3 the dispatch and its session stay bound to the selected workspace", c do
    {id, version} = register(c.workspace, ["read", "work"])
    run = start!()

    assert %{
             "workspace_id" => ^id,
             "version" => ^version,
             "node" => "local",
             "session" => "session:1",
             "window" => "w",
             "block" => "block:1"
           } = Map.get(run, :rex_scope)

    refute Jason.encode!(Map.get(run, :rex_scope)) =~ c.root
    assert Map.get(Work.get(run.id), :rex_scope) == Map.get(run, :rex_scope)
  end

  test "K76-AC4 a read-only policy denies dispatch before Rex runs", c do
    register(c.workspace, ["read"])
    assert {:error, _} = Work.start(ticket(), %{"place" => "rex"})
    refute File.exists?(Path.join(c.root, "rex.log"))
    assert Work.runs(ticket().repository, ticket().number) == []
  end

  test "K76-AC4 another repository does not replace the current workspace", c do
    register(c.workspace, ["read"], "example/other")
    run = start!()
    assert %{"node" => "local", "workspace_id" => _, "version" => _} = Map.get(run, :rex_scope)
  end

  test "K76-AC4 a changed policy or substituted session prevents input", c do
    register(c.workspace, ["read", "work"])
    run = start!()
    log = Path.join(c.root, "rex.log")
    File.write!(log, "")
    assert {:error, _} = Work.say(%{run | session: "other"}, nil, "Continue")
    register(c.workspace, ["read"])
    assert {:error, _} = Work.say(run, nil, "Continue")
    assert {:error, _} = Work.stop(run)
    assert File.read!(log) == ""
  end

  test "K76-AC4 a new executable cannot take over a saved session", c do
    run = start!()
    log = Path.join(c.root, "rex.log")
    File.write!(log, "")
    path = Path.join(c.root, "bin/rex")
    File.write!(path, "#!/bin/sh\necho unexpected >> #{log}\n")
    assert {:error, _} = Work.say(run, nil, "Continue")
    assert File.read!(log) == ""
  end

  test "K76-AC5 a changed pane does not resume an attempt", c do
    # The fixture ends the first program with a pending turn. A saved pane is checked
    # independently of another tab's label or a live terminal elsewhere.
    run = start!()
    assert {:error, _} = Work.Server.key(%{run | block: "block:other"}, "enter")
    refute read(c.root, "rex.log") =~ "block:other"
  end

  test "K76-AC5 a matching session and window cannot substitute an unrelated pane", c do
    run = start!()
    run = Work.update(run, mode: "steps", state: "working")
    {:ok, run} = RexScope.pin(run)

    {:ok, attempt} =
      Attempts.start(run, [], 2, "claude", state: "working", window: "w", block: "block:1")

    run = Work.update(run, RexScope.location(run, run.session, "w", "block:1", attempt.id))
    windows!(c.root, ["w"])

    File.write!(
      Path.join(c.root, "blocks.json"),
      Jason.encode!(%{blocks: [%{block_id: "block:other"}]})
    )

    File.write!(Path.join(c.root, "rex.log"), "")
    assert :ok = Runner.resume(run)
    assert Work.get(run.id).message =~ "Inspect Rex"
    log = read(c.root, "rex.log")
    assert log =~ "window ls -s session:1"
    assert log =~ "block ls -s session:1 -w w"
    refute log =~ "send"
    refute log =~ "new "
    assert Attempts.open(Attempts.list(run)).id == attempt.id
  end

  test "K76-AC4 a registered work policy does not authorize a push", c do
    register(c.workspace, ["read", "work"])
    assert {:error, _} = Work.start(ticket(), %{"place" => "rex", "may_push" => "true"})
    refute File.exists?(Path.join(c.root, "rex.log"))
  end
end
