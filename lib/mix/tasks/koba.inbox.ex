defmodule Mix.Tasks.Koba.Inbox do
  @shortdoc "Shows a synthetic inbox draft without external access"
  @moduledoc "Run `mix koba.inbox --demo`. It does not read or send real messages."
  use Mix.Task
  alias Koba.Inbox
  alias Koba.Workspaces.Registry

  @impl true
  def run(["--demo"]) do
    root = %{"node" => "local", "name" => "main", "path" => "/synthetic"}
    config = %{"schema_version" => 1, "repositories" => [%{"repository" => "example/app"}]}
    {:ok, registry, id} = Registry.import_legacy(Registry.empty(), config, root)

    policy = %{
      "tracker_account" => "demo",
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
      "source_id" => "demo-1",
      "workspace_id" => id,
      "version" => version,
      "repository" => "example/app",
      "title" => "Add a search",
      "body" => "Find a saved item."
    }

    {:ok, state, first} = Inbox.ingest(Inbox.empty(), registry, rules, identity, message)
    {:ok, _, replay} = Inbox.ingest(state, registry, rules, identity, message)
    Mix.shell().info(Jason.encode!(%{synthetic: true, first: first, replay: replay.disposition}))
  end

  def run(_), do: Mix.raise("Use --demo. This command does not read or send real messages.")
end
