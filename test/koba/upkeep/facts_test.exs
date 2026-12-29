defmodule Koba.Upkeep.FactsTest do
  use Koba.DataCase, async: false

  import Koba.{BoardFixture, GitFixture}

  alias Koba.{Pulls, Workspace}
  alias Koba.Upkeep.{Facts, Source}
  alias Koba.Workspace.Local

  setup {Koba.FolderFixture, :folder}

  @stale %{"stale" => %{"from" => ["In Progress"], "days" => 7, "to" => "Stale"}}

  setup %{tmp_dir: root} do
    before = Application.get_env(:koba, :workspace)
    Application.put_env(:koba, :workspace, root)
    on_exit(fn -> Application.put_env(:koba, :workspace, before) end)
    clone = repository!(Path.join(root, "repo"), "git@github.com:example/repo.git")
    git!(clone, ~w(update-ref refs/remotes/origin/main HEAD))
    git!(clone, ~w(symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main))
    %{clone: clone}
  end

  defp facts!(items) do
    github!(items)
    # GitHub says which repositories have tickets.
    counts = [%{"repository" => "example/repo", "issues" => 5, "archived" => false}]
    :ok = Workspace.observe(&Workspace.scan/0, fn -> {:ok, counts} end)
    {:ok, source} = Source.all("example/repo", rules(@stale))
    Facts.new(source, rules(@stale))
  end

  test "the state of the work comes from Git and from pull requests, and not from the board", %{
    clone: clone
  } do
    commit!(clone, "docs: done\n\nRefs #1")
    git!(clone, ~w(update-ref refs/remotes/origin/main HEAD))
    git!(clone, ~w(checkout -q -b feat/GH-2-example))
    commit!(clone, "feat: new")

    items = for(n <- 1..4, do: issue(n, status: "Done")) ++ [pull(5, branch: "fix/GH-3-example")]
    facts = facts!(items)
    assert Enum.map(1..5, &facts[&1].state) == ["on_main", "started", "started", nil, "started"]
    refute Enum.any?(Map.values(facts), & &1.active?)
  end

  test "the activity is the newest comment, commit, pull request, or change of the status", %{
    clone: clone
  } do
    old = "2026-12-01T10:00:00Z"

    items = [
      issue(1, status: "In Progress", commented_at: "2026-12-10T10:00:00Z"),
      issue(2, status: "In Progress", status_at: "2026-12-11T10:00:00Z"),
      issue(3, status: "In Progress"),
      issue(4, status: "In Progress"),
      issue(6),
      pull(5, branch: "none", closes: [4], committed_at: "2026-12-12T10:00:00Z")
    ]

    commit!(clone, "fix: a part\n\nRefs #3")
    facts = facts!(items)
    assert facts[1].at == ~U[2026-12-10 10:00:00Z]
    assert facts[2].at == ~U[2026-12-11 10:00:00Z]
    assert DateTime.diff(DateTime.utc_now(), facts[3].at) in -5..120
    assert facts[4].at == ~U[2026-12-12 10:00:00Z]
    # It cannot be stale, so Koba does not ask Git.
    assert facts[6].at == nil
    assert old < "2026-12-10"
  end

  test "a number is not a part of another number", %{clone: clone} do
    commit!(clone, "fix: a part\n\nRefs #70")
    assert Local.worked_at(clone, 7, []) == nil
    assert %DateTime{} = Local.worked_at(clone, 70, [])

    assert Pulls.keys(%{
             "repository" => "Example/repo",
             "branch" => "GH-7",
             "title" => "a",
             "closes" => [],
             "url" => "u"
           }) ==
             ["example/repo#7", "u"]
  end

  test "an item with an active agent of Koba is not stale", %{clone: _} do
    Repo.insert!(%Koba.Work.Run{
      id: Ecto.UUID.generate(),
      repository: "Example/Repo",
      number: "1",
      title: "a",
      place: "headless",
      clone: "/none",
      folder: "/none",
      branch: "a",
      prompt: "a",
      state: "working",
      started_at: DateTime.utc_now(:second),
      changed_at: DateTime.utc_now(:second)
    })

    assert %{active?: true, at: nil} = facts!([issue(1, status: "In Progress")])[1]
  end
end
