defmodule Koba.Setup.PreviewWordsTest do
  @moduledoc "The preview of one repository in words (#123)."
  use ExUnit.Case, async: false

  import Koba.GitFixture, only: [git!: 2]

  alias Koba.Config
  alias Koba.Setup.Preview

  setup do
    root = Path.join(System.tmp_dir!(), "koba-preview-#{System.unique_integer([:positive])}")
    clone = Path.join(root, "app")
    File.mkdir_p!(clone)
    git!(clone, ~w(init -q))
    git!(clone, ~w(symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk))

    before = Application.get_env(:koba, :workspace)
    Application.put_env(:koba, :workspace, root)

    on_exit(fn ->
      Application.put_env(:koba, :workspace, before)
      File.rm_rf(root)
    end)

    %{root: root}
  end

  defp report(paths, entries \\ []) do
    {:ok, config} = Config.normalize(%{"schema_version" => 1, "repositories" => entries})
    rows = for path <- paths, do: %{path: path, repository: "Example/App", submodule?: false}
    %{config: config, repositories: rows, config_error: nil}
  end

  test "a clone gives the workspace, the tracker, the workflow and its default branch", context do
    assert {:ok, %{facts: facts}} =
             Preview.build(report(["app"]), %{"repository" => "example/app"})

    assert facts.workspace == context.root
    assert facts.clone == "app"
    assert facts.tracker == ["GitHub issues of Example/App"]
    assert facts.default_branch == "trunk"
    assert facts.branch_source == "from the clone"
    assert facts.workflow == "the branch trunk"
    assert facts.missing == []
  end

  test "the saved entry wins, and the workflow names each stage" do
    saved = %{
      "repository" => "Example/App",
      "path" => "app",
      "github_issues" => false,
      "default_branch" => "dev",
      "linear_projects" => [%{"id" => "a", "name" => "Example"}],
      "flow" => %{"branches" => ["dev", "main"], "production_tag" => "v*"}
    }

    assert {:ok, %{facts: facts}} =
             Preview.build(report(["app"], [saved]), %{"repository" => "example/app"})

    assert facts.tracker == ["Linear project Example"]
    assert facts.default_branch == "dev"
    assert facts.branch_source == "from the saved entry"
    assert facts.workflow == "the branch dev, then the branch main, then the tag v*"
    assert facts.missing == []
  end

  test "a repository without a clone and without a tracker lists the missing inputs" do
    entry = %{"repository" => "Example/Other", "github_issues" => false}

    assert {:ok, %{facts: facts}} =
             Preview.build(report([], [entry]), %{"repository" => "example/other"})

    assert facts.clone == nil
    assert facts.default_branch == nil
    assert [clone, tracker, branch] = facts.missing
    assert clone =~ "clone"
    assert tracker =~ "tracker"
    assert branch =~ "default branch"
  end
end
