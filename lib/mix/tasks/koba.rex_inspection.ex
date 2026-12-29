defmodule Mix.Tasks.Koba.RexInspection do
  @shortdoc "Shows a synthetic read-only Rex inspection"
  @moduledoc "Run `mix koba.rex_inspection --demo`. It contacts no Rex server."
  use Mix.Task
  alias Koba.Workspaces.Registry
  alias Koba.Work.{Run, Attempt}
  alias Koba.Inspection.{Rex, RexDemo}

  @impl true
  def run(["--demo"]) do
    root = %{"node" => "local", "name" => "main", "path" => "/synthetic"}
    config = %{"schema_version" => 1, "repositories" => [%{"repository" => "example/app"}]}
    {:ok, registry, id} = Registry.import_legacy(Registry.empty(), config, root)

    policy = %{
      "tracker_account" => "demo",
      "allowed_actions" => ["read"],
      "instructions" => [],
      "budget" => nil,
      "model" => nil,
      "rex_target" => "local"
    }

    {:ok, registry, version} =
      Registry.configure(registry, id, [root], config["repositories"], policy)

    run = %Run{
      id: "run",
      repository: "example/app",
      number: "7",
      place: "rex",
      mode: "steps",
      session: "session:demo"
    }

    attempt = %Attempt{id: "attempt", run_id: "run", window: "window:demo", block: "block:demo"}

    {:ok, result} =
      Rex.probe(
        registry,
        %{workspace_id: id, version: version, node: "local"},
        run,
        attempt,
        RexDemo
      )

    Mix.shell().info(Jason.encode!(%{synthetic: true, inspection: result}))
  end

  def run(_), do: Mix.raise("Use --demo. This command does not connect to Rex.")
end
