defmodule Koba.S119WorkspaceIdentityTest do
  @moduledoc "A run keeps the workspace and the clone of its preview. See K71."
  use Koba.DataCase, async: false

  import Koba.AgentFixture
  alias Koba.{Work, Workspace}
  alias Koba.Workspaces.Registry

  setup do
    root = agents!()
    %{workspace: Path.join(root, "workspace")}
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

  defp policy(budget) do
    %{
      "allowed_actions" => ["read", "work"],
      "tracker_account" => nil,
      "instructions" => [],
      "model" => nil,
      "budget" => budget,
      "rex_target" => "local"
    }
  end

  # Another workspace has a clone with the same repository name.
  defp register(root, budget, other \\ "/synthetic/other") do
    path = Registry.path(root)
    File.mkdir_p!(Path.dirname(path))
    File.chmod!(Path.dirname(path), 0o700)

    registry =
      for {id, folder} <- [{"other", other}, {"mine", root}], reduce: Registry.empty() do
        registry ->
          {:ok, registry} = Registry.create(registry, id, id, "owner")
          binding = %{"node" => "local", "name" => "main", "path" => folder}
          entry = %{"repository" => "example/repo", "path" => "repo"}

          {:ok, registry, _} =
            Registry.configure(registry, id, [binding], [entry], policy(budget))

          registry
      end

    :ok = Registry.save(path, registry)
    {:ok, %{version: version}} = Registry.pin(registry, "mine")
    version
  end

  defp preview!(options) do
    {:ok, identity} = Work.preview(ticket(), options)
    # The queue keeps the options as JSON.
    Map.put(options, "workspace", identity |> Jason.encode!() |> Jason.decode!())
  end

  defp held(options) do
    assert {:error, reason} = Work.start(ticket(), options)
    assert Work.runs("example/repo", 41) == []
    reason
  end

  # Koba takes the clone with the most commits first, so ordinary work can change the order.
  defp clones(commits) do
    today = Koba.Workspace.Local.days() |> List.last() |> Date.to_iso8601()

    rows =
      for {path, count} <- commits do
        %{
          "repository" => "example/repo",
          "path" => path,
          "parent" => nil,
          "commits" => %{today => count}
        }
      end

    :ok = Workspace.observe(fn -> %{repositories: rows, tickets: %{}} end, fn -> {:ok, []} end)
  end

  test "K71-AC5 the saved run has the workspace, version and clone of the preview", c do
    version = register(c.workspace, 1)
    options = preview!(%{"place" => "rex"})
    clone = Path.join(c.workspace, "repo")

    assert %{"workspace_id" => "mine", "version" => ^version, "clone" => ^clone} =
             options["workspace"]

    assert {:ok, run} = Work.start(ticket(), options)
    assert %{"workspace_id" => "mine", "version" => ^version} = Work.get(run.id).rex_scope
    assert Work.get(run.id).clone == clone
  end

  test "K71-AC5 a workspace without a registry has the same identity in the run", _c do
    options = preview!(%{"place" => "rex"})
    assert {:ok, run} = Work.start(ticket(), options)
    keys = ~w(workspace_id version node)
    assert Map.take(run.rex_scope, keys) == Map.take(options["workspace"], keys)
  end

  for place <- ~w(headless rex) do
    test "K71-AC6 changed settings hold a #{place} start", c do
      register(c.workspace, 1)
      options = preview!(%{"place" => unquote(place)})
      register(c.workspace, 2)
      assert held(options) =~ "The workspace settings changed"
    end
  end

  test "K71-AC6 another root holds the start", c do
    options = preview!(%{"place" => "headless"})
    other = Path.join(Path.dirname(c.workspace), "other")
    File.cp_r!(c.workspace, other)
    Application.put_env(:koba, :workspace, other)
    on_exit(fn -> Application.put_env(:koba, :workspace, c.workspace) end)
    assert held(options) =~ "The workspace root changed"
  end

  test "K71-AC6 a new folder at the same path holds the start", c do
    options = preview!(%{"place" => "headless"})
    clone = Path.join(c.workspace, "repo")
    File.rename!(clone, clone <> "-old")
    File.cp_r!(clone <> "-old", clone)
    assert held(options) =~ "The clone changed"
  end

  test "K71-AC6 two clones with the same repository name do not swap", c do
    File.cp_r!(Path.join(c.workspace, "repo"), Path.join(c.workspace, "copy"))
    Repo.update_all(Koba.Workspace.Read, set: [config: Koba.Config.empty()])
    clones(%{"repo" => 2, "copy" => 1})
    options = preview!(%{"place" => "headless"})
    assert options["workspace"]["clone"] == Path.join(c.workspace, "repo")
    clones(%{"repo" => 2, "copy" => 3})
    assert held(options) =~ "The clone changed"
  end

  test "K71-AC6 the workspace of another clone does not supply an identity", c do
    register(c.workspace, 1)
    options = preview!(%{"place" => "headless"})
    path = Registry.path(c.workspace)
    {:ok, registry} = Registry.load(path)

    only =
      Map.update!(registry, "workspaces", &Enum.filter(&1, fn w -> w["id"] == "other" end))

    :ok = Registry.save(path, only)
    assert held(options) =~ "No registered workspace has this clone"
    assert {:error, "No registered workspace" <> _} = Work.preview(ticket(), options)
  end

  test "K71-AC6 another computer needs its own preview", c do
    Work.save_setting(folders: %{"mini" => c.workspace})
    options = preview!(%{"place" => "rex"})
    assert held(Map.put(options, "server", "mini")) =~ "The computer changed"
  end

  test "K71-AC6 an incomplete preview does not start", _c do
    assert held(%{"place" => "headless", "workspace" => %{}}) =~ "Preview the start again"
  end
end
