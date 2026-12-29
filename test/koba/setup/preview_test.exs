defmodule Koba.Setup.PreviewTest do
  use ExUnit.Case, async: true

  alias Koba.Config
  alias Koba.Setup.Preview

  defp report(paths, entries \\ []) do
    {:ok, config} = Config.normalize(%{"schema_version" => 1, "repositories" => entries})
    rows = for path <- paths, do: %{path: path, repository: "Example/App", submodule?: false}
    %{config: config, repositories: rows, config_error: nil}
  end

  test "K58-AC1 one clone gives a valid entry and a new name needs a clone" do
    assert {:ok, preview} = Preview.build(report(["app"]), %{"repository" => " example/app "})
    assert preview.local? and not preview.existing?

    assert %{"repository" => "Example/App", "path" => "app", "github_issues" => true} =
             Jason.decode!(preview.json)

    assert {:ok, other} = Preview.build(report([]), %{"repository" => "example/other"})
    refute other.local?
    assert Jason.decode!(other.json)["path"] == nil
  end

  test "K58-AC2 choose a clone and preserve existing fields without copying the workspace" do
    saved = %{
      "repository" => "Example/App",
      "path" => "original",
      "github_issues" => false,
      "default_branch" => "dev",
      "linear_projects" => [%{"id" => "a", "name" => "Example"}],
      "flow" => %{"branches" => ["dev", "main"]}
    }

    report = report(["original", "other"], [saved, %{"repository" => "example/hidden"}])
    assert {:error, reason} = Preview.build(report, %{"repository" => "EXAMPLE/app"})
    assert reason =~ "Choose"

    assert {:ok, preview} =
             Preview.build(report, %{"repository" => "EXAMPLE/app", "path" => "other"})

    assert preview.existing?
    entry = Jason.decode!(preview.json)
    assert Map.take(entry, Map.keys(saved)) == %{saved | "path" => "other"}
    refute preview.json =~ "hidden"
    assert Config.find(report.config, "example/app")["path"] == "original"
  end

  test "K58-AC3 refuse invalid names, unreported folders and invalid settings" do
    for name <- ["", "bad", "a/name next", "../app", "org/..", "a/b/c", "-a/b", nil, %{}] do
      assert {:error, _} = Preview.build(report([]), %{"repository" => name})
    end

    for path <- ["/tmp", "../other", "missing", %{}] do
      assert {:error, _} =
               Preview.build(report(["one"]), %{"repository" => "example/app", "path" => path})
    end

    assert {:error, _} =
             Preview.build(%{report([]) | config_error: "invalid"}, %{
               "repository" => "example/app"
             })
  end
end
