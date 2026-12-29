defmodule Koba.InboxTest do
  use ExUnit.Case, async: true
  alias Koba.Inbox
  alias Koba.Workspaces.Registry

  defp fixture do
    root = %{"node" => "local", "name" => "main", "path" => "/synthetic"}
    config = %{"schema_version" => 1, "repositories" => [%{"repository" => "example/app"}]}
    {:ok, registry, id} = Registry.import_legacy(Registry.empty(), config, root)

    policy = %{
      "tracker_account" => "account-a",
      "allowed_actions" => ["work"],
      "instructions" => [],
      "budget" => nil,
      "model" => nil,
      "rex_target" => "local"
    }

    {:ok, registry, version} =
      Registry.configure(registry, id, [root], config["repositories"], policy)

    rules = [
      %{
        "source" => "fixture",
        "sender" => "operator",
        "workspace_id" => id,
        "repository" => "example/app"
      }
    ]

    identity = %{"source" => "fixture", "sender" => "operator"}

    message = %{
      "source_id" => "message-1",
      "workspace_id" => id,
      "version" => version,
      "repository" => "example/app",
      "title" => "Add a search",
      "body" => "Find a saved item."
    }

    {registry, rules, identity, message}
  end

  test "K79-AC1 duplicate source message has one scoped draft" do
    {registry, rules, identity, message} = fixture()

    assert {:ok, first, %{disposition: "added", executable: false}} =
             Inbox.ingest(Inbox.empty(), registry, rules, identity, message)

    assert {:ok, ^first, %{disposition: "duplicate"}} =
             Inbox.ingest(first, registry, rules, identity, message)

    assert length(first["entries"]) == 1

    assert {:error, :conflict} =
             Inbox.ingest(first, registry, rules, identity, %{message | "title" => "Changed"})
  end

  test "K79-AC2 unapproved, foreign, stale and extra fields are refused" do
    {registry, rules, identity, message} = fixture()

    assert {:error, :unauthorized} =
             Inbox.ingest(
               Inbox.empty(),
               registry,
               rules,
               %{identity | "sender" => "other"},
               message
             )

    assert {:error, :unauthorized} =
             Inbox.ingest(Inbox.empty(), registry, rules, identity, %{
               message
               | "repository" => "other/app"
             })

    assert {:error, :stale} =
             Inbox.ingest(Inbox.empty(), registry, rules, identity, %{
               message
               | "version" => String.duplicate("0", 64)
             })

    assert {:error, :invalid} =
             Inbox.ingest(
               Inbox.empty(),
               registry,
               rules,
               identity,
               Map.put(message, "command", "run")
             )
  end

  test "K79-AC1 a local inbox survives restart and replay" do
    {registry, rules, identity, message} = fixture()
    dir = Path.join(System.tmp_dir!(), "koba-inbox-#{System.unique_integer([:positive])}")
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    on_exit(fn -> File.rm_rf(dir) end)
    path = Path.join(dir, "inbox.json")
    assert {:ok, %{disposition: "added"}} = Inbox.append(path, registry, rules, identity, message)

    assert {:ok, %{disposition: "duplicate"}} =
             Inbox.append(path, registry, rules, identity, message)

    assert {:ok, %{"entries" => [_]}} = Inbox.load(path)
  end

  test "K79-AC2 the same repository in another workspace cannot receive a duplicate" do
    {registry, rules, identity, message} = fixture()
    binding = %{"node" => "local", "name" => "main", "path" => "/other"}
    legacy = %{"schema_version" => 1, "repositories" => [%{"repository" => "example/app"}]}
    {:ok, registry, other} = Registry.import_legacy(registry, legacy, binding)

    policy = %{
      "tracker_account" => "account-b",
      "allowed_actions" => ["work"],
      "instructions" => [],
      "budget" => nil,
      "model" => nil,
      "rex_target" => "local"
    }

    {:ok, registry, version} =
      Registry.configure(registry, other, [binding], legacy["repositories"], policy)

    {:ok, state, _} = Inbox.ingest(Inbox.empty(), registry, rules, identity, message)
    foreign = %{message | "workspace_id" => other, "version" => version}
    assert {:error, :unauthorized} = Inbox.ingest(state, registry, rules, identity, foreign)

    other_rule = %{
      "source" => "fixture",
      "sender" => "operator",
      "workspace_id" => other,
      "repository" => "example/app"
    }

    assert {:error, :conflict} =
             Inbox.ingest(state, registry, [other_rule | rules], identity, foreign)
  end

  test "K79-AC2 a saved draft is checked again after policy changes" do
    {registry, rules, identity, message} = fixture()

    {:ok, state, %{entry_id: id}} =
      Inbox.ingest(Inbox.empty(), registry, rules, identity, message)

    assert {:error, :unauthorized} = Inbox.preview(state, registry, [], identity, id)

    assert {:ok, %{executable: false, authentication: "caller_asserted"}} =
             Inbox.preview(state, registry, rules, identity, id)
  end

  test "routes an authorized message once to the local backlog" do
    {registry, rules, identity, message} = fixture()

    {:ok, state, %{entry_id: id}} =
      Inbox.ingest(Inbox.empty(), registry, rules, identity, message)

    assert {:ok, routed, %{entry_id: ^id, workspace_id: workspace, draft: draft}} =
             Inbox.route(state, registry, rules, identity, id)

    assert workspace == message["workspace_id"]
    assert draft == %{title: "Add a search", body: "Find a saved item."}
    assert routed["backlog"] == [id]
    assert {:error, :duplicate} = Inbox.route(routed, registry, rules, identity, id)
    assert {:error, :unauthorized} = Inbox.route(state, registry, [], identity, id)
  end

  test "refuses rules that route the same source and repository to multiple workspaces" do
    {registry, rules, identity, message} = fixture()

    {:ok, state, %{entry_id: id}} =
      Inbox.ingest(Inbox.empty(), registry, rules, identity, message)

    other = %{hd(rules) | "workspace_id" => "other-workspace"}
    assert {:error, :ambiguous} = Inbox.route(state, registry, [other | rules], identity, id)
    assert state == elem(Inbox.ingest(Inbox.empty(), registry, rules, identity, message), 1)
  end

  test "persists a route and rejects it after reload" do
    {registry, rules, identity, message} = fixture()
    dir = Path.join(System.tmp_dir!(), "koba-route-#{System.unique_integer([:positive])}")
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    on_exit(fn -> File.rm_rf(dir) end)
    path = Path.join(dir, "inbox.json")
    {:ok, %{entry_id: id}} = Inbox.append(path, registry, rules, identity, message)
    assert {:ok, %{entry_id: ^id}} = Inbox.route_file(path, registry, rules, identity, id)
    assert {:error, :duplicate} = Inbox.route_file(path, registry, rules, identity, id)
    assert {:ok, %{"backlog" => [^id]}} = Inbox.load(path)
  end

  test "K79-AC1 the demo is synthetic and does not publish" do
    import ExUnit.CaptureIO
    output = capture_io(fn -> Mix.Tasks.Koba.Inbox.run(["--demo"]) end)

    assert {:ok,
            %{"synthetic" => true, "replay" => "duplicate", "first" => %{"executable" => false}}} =
             Jason.decode(String.trim(output))
  end
end
