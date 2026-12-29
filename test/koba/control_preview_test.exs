defmodule Koba.ControlPreviewTest do
  use ExUnit.Case, async: true
  alias Koba.Workspaces.Registry
  alias Koba.Control.Preview

  defp fixture do
    root = %{"node" => "node-a", "name" => "main", "path" => "/synthetic"}
    config = %{"schema_version" => 1, "repositories" => [%{"repository" => "example/app"}]}
    {:ok, registry, id} = Registry.import_legacy(Registry.empty(), config, root)

    policy = %{
      "tracker_account" => "account-a",
      "allowed_actions" => ["read", "work"],
      "instructions" => [],
      "budget" => nil,
      "model" => nil,
      "rex_target" => "node-a"
    }

    {:ok, registry, version} =
      Registry.configure(registry, id, [root], config["repositories"], policy)

    request = %{
      workspace_id: id,
      version: version,
      node: "node-a",
      repository: "example/app",
      number: "7",
      action: "work"
    }

    {registry, request}
  end

  test "K73-AC1 a test control has a scoped policy result and no authority" do
    {registry, request} = fixture()

    assert {:ok,
            %{
              workspace_id: id,
              node: "node-a",
              action: "work",
              policy_allows: true,
              executable: false
            }} = Preview.check(registry, request)

    assert id == request.workspace_id
  end

  test "K73-AC2 a stale version, foreign ticket or node is refused" do
    {registry, request} = fixture()

    assert {:error, :stale} =
             Preview.check(registry, %{request | version: String.duplicate("0", 64)})

    assert {:error, :not_found} = Preview.check(registry, %{request | repository: "other/app"})
    assert {:error, :node} = Preview.check(registry, %{request | node: "node-b"})
    assert {:error, :invalid} = Preview.check(registry, Map.put(request, :input, "command"))
  end

  test "K73-AC1 a denied action stays a preview" do
    {registry, request} = fixture()

    assert {:ok, %{policy_allows: false, executable: false, authentication: "not_checked"}} =
             Preview.check(registry, %{request | action: "deploy"})
  end

  test "K73-AC1 the CLI checks a synthetic registry without a write" do
    import ExUnit.CaptureIO
    {registry, request} = fixture()
    dir = Path.join(System.tmp_dir!(), "koba-control-#{System.unique_integer([:positive])}")
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    on_exit(fn -> File.rm_rf(dir) end)
    path = Path.join(dir, "registry.json")
    :ok = Registry.save(path, registry)
    before = File.read!(path)

    args = [
      "--registry",
      path,
      "--workspace",
      request.workspace_id,
      "--version",
      request.version,
      "--node",
      request.node,
      "--repository",
      request.repository,
      "--number",
      request.number,
      "--action",
      request.action
    ]

    output = capture_io(fn -> Mix.Tasks.Koba.Control.run(args) end)

    assert {:ok, %{"policy_allows" => true, "executable" => false}} =
             Jason.decode(String.trim(output))

    assert File.read!(path) == before
  end
end
