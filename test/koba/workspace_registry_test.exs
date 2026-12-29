defmodule Koba.WorkspaceRegistryTest do
  use ExUnit.Case, async: true

  alias Koba.Workspaces.Registry

  defp legacy,
    do: %{
      "schema_version" => 1,
      "repositories" => [%{"repository" => "example/app", "path" => "app"}]
    }

  defp root(path), do: %{"node" => "node-a", "name" => "main", "path" => path}

  defp policy(account),
    do: %{
      "tracker_account" => account,
      "allowed_actions" => ["read"],
      "instructions" => ["AGENTS.md"],
      "budget" => 10,
      "model" => "model-a",
      "rex_target" => "node-a"
    }

  test "K71-AC1 legacy import has stable identity and preview collisions" do
    registry = Registry.empty()

    assert {:ok, %{repositories: 1, duplicates: 0, root_conflicts: 0}} =
             Registry.preview_import(registry, legacy(), root("/one"))

    assert {:ok, one, id} = Registry.import_legacy(registry, legacy(), root("/one"))
    assert {:ok, ^one, ^id} = Registry.import_legacy(one, legacy(), root("/one"))

    duplicate =
      put_in(legacy()["repositories"], [
        %{"repository" => "example/app"},
        %{"repository" => "EXAMPLE/APP"}
      ])

    assert {:ok, %{duplicates: 1}} = Registry.preview_import(registry, duplicate, root("/one"))
    assert {:error, :duplicates} = Registry.import_legacy(registry, duplicate, root("/one"))
  end

  test "K71-AC2 workspace IDs separate tickets and policy on one node" do
    {:ok, first, a} = Registry.import_legacy(Registry.empty(), legacy(), root("/one"))
    {:ok, both, b} = Registry.import_legacy(first, legacy(), root("/two"))
    assert a != b

    {:ok, both, _} =
      Registry.configure(both, a, [root("/one")], legacy()["repositories"], policy("account-a"))

    {:ok, both, _} =
      Registry.configure(both, b, [root("/two")], legacy()["repositories"], policy("account-b"))

    assert {:ok, %{workspace_id: ^a, repository: "example/app", number: "7"}} =
             Registry.ticket(both, a, "example/app", "7")

    assert {:ok, %{workspace_id: ^b}} = Registry.ticket(both, b, "example/app", "7")
    assert {:error, :not_found} = Registry.ticket(both, b, "other/repo", "7")
    assert {:ok, %{policy: %{"tracker_account" => "account-a"}}} = Registry.pin(both, a)
    assert {:ok, %{policy: %{"tracker_account" => "account-b"}}} = Registry.pin(both, b)
    assert {:ok, ^both, ^a} = Registry.import_legacy(both, legacy(), root("/one"))
  end

  test "K71-AC3 assignments retain a configuration version" do
    {:ok, registry, id} = Registry.import_legacy(Registry.empty(), legacy(), root("/one"))
    {:ok, old} = Registry.pin(registry, id)

    {:ok, changed, _} =
      Registry.configure(
        registry,
        id,
        [root("/two")],
        legacy()["repositories"],
        policy("account-a")
      )

    assert {:ok, ^old} = Registry.version(changed, id, old.version)
    assert {:ok, new} = Registry.pin(changed, id)
    assert new.version != old.version
    assert hd(old.roots)["path"] == "/one"
  end

  test "K71-AC4 explicit local file preserves state and rejects malformed input" do
    directory =
      Path.join(System.tmp_dir!(), "koba-registry-#{System.unique_integer([:positive])}")

    File.mkdir!(directory)
    File.chmod!(directory, 0o700)
    path = Path.join(directory, "registry.json")
    on_exit(fn -> File.rm_rf(directory) end)
    assert {:ok, registry, _} = Registry.import_legacy(Registry.empty(), legacy(), root("/one"))
    assert :ok = Registry.save(path, registry)
    assert {:ok, ^registry} = Registry.load(path)
    File.write!(path, "{}")
    assert {:error, :invalid} = Registry.load(path)
  end

  test "K71-AC3 an edit cannot replace a newer version or grant a viewer edits" do
    dir = Path.join(System.tmp_dir!(), "koba-registry-edit-#{System.unique_integer([:positive])}")
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    on_exit(fn -> File.rm_rf(dir) end)
    path = Path.join(dir, "registry.json")
    {:ok, registry, id} = Registry.import_legacy(Registry.empty(), legacy(), root("/one"))
    :ok = Registry.save(path, registry)
    {:ok, old} = Registry.pin(registry, id)
    entry = %{"repository" => "example/next", "path" => nil, "root" => "main"}
    assert {:ok, new_version} = Registry.put_repository(path, id, old.version, entry)
    assert new_version != old.version
    assert {:error, :changed} = Registry.put_repository(path, id, old.version, entry)
    assert {:ok, updated} = Registry.load(path)
    assert {:ok, ^old} = Registry.version(updated, id, old.version)
    {:ok, with_viewer} = Registry.create(updated, "viewer", "Viewer", "viewer")

    assert {:error, :forbidden} =
             Registry.configure(with_viewer, "viewer", [root("/other")], [], policy("account-a"))

    assert {:error, :invalid} =
             Registry.configure(
               updated,
               id,
               [root("/one")],
               [],
               Map.put(policy("account-a"), "token", "secret")
             )
  end

  test "K71-AC1 the CLI previews, imports twice, and validates without paths" do
    import ExUnit.CaptureIO
    dir = Path.join(System.tmp_dir!(), "koba-registry-cli-#{System.unique_integer([:positive])}")
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    on_exit(fn -> File.rm_rf(dir) end)
    file = Path.join(dir, "registry.json")
    config = Path.join(dir, "legacy.json")
    File.write!(config, Jason.encode!(legacy()))

    args = [
      "--registry",
      file,
      "--config",
      config,
      "--root",
      "/synthetic-private-root",
      "--node",
      "node-a"
    ]

    output = capture_io(fn -> Mix.Tasks.Koba.Workspaces.run(["preview" | args]) end)

    assert {:ok, %{"repositories" => 1, "root_conflicts" => 0}} =
             Jason.decode(String.trim(output))

    refute output =~ "/synthetic-private-root"
    first = capture_io(fn -> Mix.Tasks.Koba.Workspaces.run(["import" | args]) end)
    second = capture_io(fn -> Mix.Tasks.Koba.Workspaces.run(["import" | args]) end)
    assert first == second
    output = capture_io(fn -> Mix.Tasks.Koba.Workspaces.run(["validate", "--registry", file]) end)
    refute output =~ "/synthetic-private-root"

    assert {:ok, [%{"id" => _, "roots" => [%{"node" => "node-a", "name" => "main"}]}]} =
             Jason.decode(String.trim(output))
  end

  test "K71-AC2 a repository cannot escape a named root or share an overlapping root" do
    {:ok, registry, first} = Registry.import_legacy(Registry.empty(), legacy(), root("/one"))

    assert {:error, :root_conflict} =
             Registry.import_legacy(registry, legacy(), root("/one/child"))

    bad = [%{"repository" => "example/app", "path" => "../other"}]

    assert {:error, :invalid} =
             Registry.configure(registry, first, [root("/one")], bad, policy("account-a"))

    assert {:ok, %{root_conflicts: 1, conflicts: [%{workspace_id: ^first}]}} =
             Registry.preview_import(registry, legacy(), root("/one/child"))
  end

  test "K71-AC1 the CLI configures a new workspace with an explicit revision" do
    import ExUnit.CaptureIO
    dir = Path.join(System.tmp_dir!(), "koba-registry-new-#{System.unique_integer([:positive])}")
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    on_exit(fn -> File.rm_rf(dir) end)
    file = Path.join(dir, "registry.json")

    create = [
      "create",
      "--registry",
      file,
      "--workspace",
      "team-a",
      "--name",
      "Team",
      "--role",
      "owner"
    ]

    assert capture_io(fn -> Mix.Tasks.Koba.Workspaces.run(create) end) =~ "team-a"

    data =
      Jason.encode!(%{
        "roots" => [root("/one")],
        "repositories" => legacy()["repositories"],
        "policy" => policy("account-a")
      })

    revise = ["revise", "--registry", file, "--workspace", "team-a", "--version", "none"]
    output = capture_io(data, fn -> Mix.Tasks.Koba.Workspaces.run(revise) end)
    assert {:ok, %{"version" => version}} = Jason.decode(String.trim(output))
    assert {:ok, registry} = Registry.load(file)

    assert {:ok, %{workspace_id: "team-a", version: ^version}} =
             Registry.revision(registry, "team-a")
  end
end
