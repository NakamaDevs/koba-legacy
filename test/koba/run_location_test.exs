defmodule Koba.RunLocationTest do
  use Koba.DataCase, async: false

  import Koba.AgentFixture
  alias Koba.Control.Preview
  alias Koba.Inspection.Location
  alias Koba.Work
  alias Koba.Work.{Attempts, RexScope}
  alias Koba.Workspaces.Registry

  setup do
    root = agents!()
    workspace = Path.join(root, "workspace")
    register(workspace, ~w(read work))

    ticket = %{
      repository: "example/repo",
      number: 41,
      title: "Check",
      url: "https://example.test"
    }

    ticket = Map.merge(ticket, %{work: [], parts: [], step: %{number: 3}})
    {:ok, run} = Work.start(ticket, %{"place" => "rex"})
    run = wait_for(run.id, & &1.session)
    wait_until(fn -> :sys.get_state(Work.Server).programs == %{} end)
    single = run
    {run, attempt} = attempt!(run)
    now = attempt.watched_at
    File.write!(Path.join(root, "rex.log"), "")
    %{root: root, workspace: workspace, single: single, run: run, attempt: attempt, now: now}
  end

  # The fixture starts one conversation. This gives it a step attempt in the same tab.
  defp attempt!(run) do
    run = Work.update(run, mode: "steps", state: "working")
    {:ok, run} = RexScope.pin(run)

    fields = [
      state: "working",
      window: "w",
      block: run.block,
      watched_at: DateTime.utc_now(:second)
    ]

    {:ok, attempt} = Attempts.start(run, [], 2, "claude", fields)
    {Work.update(run, RexScope.location(run, run.session, "w", run.block, attempt.id)), attempt}
  end

  defp register(root, actions, repository \\ "example/repo") do
    path = Registry.path(root)
    File.mkdir_p!(Path.dirname(path))
    File.chmod!(Path.dirname(path), 0o700)
    binding = %{"node" => "local", "name" => "main", "path" => root}
    entry = %{"repository" => repository, "path" => "repo"}
    config = %{"schema_version" => 1, "repositories" => [entry]}
    {:ok, registry, id} = Registry.import_legacy(Registry.empty(), config, binding)

    policy = %{
      "allowed_actions" => actions,
      "tracker_account" => nil,
      "instructions" => [],
      "model" => nil,
      "budget" => nil,
      "rex_target" => "local"
    }

    {:ok, registry, _} = Registry.configure(registry, id, [binding], [entry], policy)
    :ok = Registry.save(path, registry)
  end

  defp action(location, name), do: Enum.find(location.actions, &(&1.name == name))

  defp hidden!(location, c) do
    assert %{state: :unknown, session: nil, block: nil, server: nil, seen_at: nil} = location
    refute inspect(location) =~ c.run.session
    refute inspect(location) =~ c.attempt.block
    assert Enum.all?(location.actions, &(&1.state != :available and is_binary(&1.reason)))
  end

  test "K76-AC6 a recent observation confirms the exact location without a Rex call", c do
    location = Location.read(c.run, c.now)
    assert location.state == :confirmed
    assert location.session == c.run.session
    assert location.block == c.attempt.block
    assert location.attempt == Attempts.label([c.attempt], c.attempt)
    assert location.seen_at == c.now
    assert read(c.root, "rex.log") == ""
    assert %{state: :available, reason: nil} = action(location, "work")
    assert %{state: :unavailable, reason: reason} = action(location, "deploy")
    assert reason =~ "does not allow"
  end

  test "K76-AC6 an old observation, and a Rex server that does not answer, are stale", c do
    assert %{state: :stale, session: "" <> _, seen_at: seen} =
             Location.read(c.run, DateTime.add(c.now, 121))

    assert seen == c.now
    Attempts.update(c.attempt, watched_at: c.now, unanswered_at: c.now)
    assert %{state: :stale} = Location.read(c.run, c.now)
  end

  test "K76-AC6 an ended run is not confirmed", c do
    run = Work.update(c.run, finished_at: c.now)
    assert %{state: :stale} = Location.read(run, c.now)
  end

  test "K76-AC6 no observation and no location are unknown", c do
    attempt = c.run |> Attempts.list() |> Attempts.tab()
    Attempts.update(attempt, watched_at: nil)
    assert %{state: :unknown, seen_at: nil, session: "" <> _} = Location.read(c.run, c.now)

    hidden!(Location.read(%{c.run | rex_scope: nil}, c.now), c)
    hidden!(Location.read(%{c.run | place: "headless"}, c.now), c)
  end

  test "K76-AC6 one conversation has a location, and no step attempt or observation", c do
    Koba.Repo.delete!(c.attempt)
    Work.update(c.run, mode: "single", rex_scope: c.single.rex_scope)
    location = Location.read(Work.get(c.run.id), c.now)
    assert %{state: :unknown, note: nil, attempt: nil, seen_at: nil} = location
    assert {location.session, location.block} == {c.run.session, c.run.block}
  end

  test "K76-AC7 a saved ID from another workspace, run or computer does not show", c do
    for {key, value} <- [
          {"workspace_id", "ws-other"},
          {"attempt_id", Ecto.UUID.generate()},
          {"session", "session:other"},
          {"block", "block:other"},
          {"window", "other"},
          {"node", "other"},
          {"machine", "other"},
          {"assignment", "other"}
        ] do
      run = %{c.run | rex_scope: Map.put(c.run.rex_scope, key, value)}
      hidden!(Location.read(run, c.now), c)
    end
  end

  test "K76-AC7 a repository that moved to another workspace hides the location", c do
    register(c.workspace, ~w(read work), "example/other")
    hidden!(Location.read(c.run, c.now), c)
  end

  test "K73-AC3 a revoked authority keeps the location, and tells why each action stops", c do
    # A real change keeps the earlier version in the registry.
    path = Registry.path(c.workspace)
    {:ok, registry} = Registry.load(path)
    id = c.run.rex_scope["workspace_id"]
    {:ok, saved} = Registry.pin(registry, id)
    policy = %{saved.policy | "allowed_actions" => ["read"]}
    {:ok, registry, _} = Registry.configure(registry, id, saved.roots, saved.repositories, policy)
    :ok = Registry.save(path, registry)
    location = Location.read(c.run, c.now)
    assert %{state: :stale, session: "" <> _} = location
    assert Enum.all?(location.actions, &(&1.state == :unavailable))
    assert action(location, "work").reason =~ "settings changed"
  end

  test "K73-AC3 without workspace settings an action is unknown, and not available", c do
    File.rm!(Registry.path(c.workspace))
    # Koba cannot confirm the workspace that the run names.
    hidden!(Location.read(c.run, c.now), c)

    # A run from a computer without a registry.
    {:ok, run} = RexScope.pin(c.run)
    run = Work.update(run, RexScope.location(run, run.session, "w", run.block, c.attempt.id))
    location = Location.read(run, c.now)
    assert location.state == :confirmed
    assert Enum.all?(location.actions, &(&1.state == :unknown and &1.reason =~ "No workspace"))
  end

  test "K73-AC3 the preview says if the policy or the role denies an action", c do
    {:ok, registry} = Registry.load(Registry.path(c.workspace))
    id = c.run.rex_scope["workspace_id"]
    {:ok, saved} = Registry.pin(registry, id)
    viewer = update_in(registry, ["workspaces", Access.all()], &Map.put(&1, "role", "viewer"))

    request = %{
      workspace_id: id,
      version: saved.version,
      node: "local",
      repository: "example/repo",
      number: "41",
      action: "work"
    }

    assert {:ok, %{policy_allows: true, denied_by: nil}} =
             Preview.check(registry, request)

    assert {:ok, %{policy_allows: false, denied_by: "role"}} = Preview.check(viewer, request)

    assert {:ok, %{policy_allows: false, denied_by: "policy"}} =
             Preview.check(viewer, %{request | action: "deploy"})
  end
end
