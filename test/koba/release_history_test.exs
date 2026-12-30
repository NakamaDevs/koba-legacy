defmodule Koba.ReleaseHistoryTest do
  use Koba.DataCase, async: false

  import Koba.GitFixture

  alias Koba.{ReleaseHistory, Workspace}
  alias Koba.Tickets.{Finding, Issue, Store}

  setup {Koba.FolderFixture, :folder}

  @config %{
    "schema_version" => 1,
    "linear" => %{"teams" => ["APP"]},
    "flow" => %{"branches" => ["main"], "production_tag" => "v*"},
    "repositories" => [
      %{
        "repository" => "example/app",
        "github_issues" => false,
        "flow" => %{"branches" => ["main"], "production_tag" => "prod-*"}
      },
      %{"repository" => "example/tool"}
    ]
  }

  setup %{tmp_dir: root} do
    before = Application.get_env(:koba, :workspace)
    Application.put_env(:koba, :workspace, root)
    # No test of this file sends a request to GitHub.
    Application.put_env(:koba, :tracker_options,
      token: "synthetic",
      retry: false,
      plug: &labels/1
    )

    on_exit(fn ->
      Application.put_env(:koba, :workspace, before)
      Application.delete_env(:koba, :tracker_options)
    end)

    file = Path.join(root, "koba.json")
    File.write!(file, Jason.encode!(@config))
    :ok = Workspace.read_config(file)
    File.rm!(file)
    :ok
  end

  # The issues of GitHub: #7 has a component and #8 is a bug.
  defp labels(conn) do
    issue = fn title, labels ->
      %{
        title: title,
        url: "https://example.test/#{title}",
        labels: %{nodes: Enum.map(labels, &%{name: &1})}
      }
    end

    Req.Test.json(conn, %{
      data: %{
        repository: %{
          i7: issue.("Seven", ["component:server"]),
          i8: issue.("Eight", ["bug"])
        }
      }
    })
  end

  defp clone!(root, name) do
    clone = repository!(Path.join(root, name), "git@github.com:example/#{name}.git")
    main!(clone)
    clone
  end

  defp main!(clone) do
    git!(clone, ~w(update-ref refs/remotes/origin/main HEAD))
    git!(clone, ~w(symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main))
    git!(clone, ~w(rev-parse HEAD))
  end

  defp scan! do
    counts = for name <- ~w(example/app example/tool), do: %{"repository" => name, "issues" => 1}
    :ok = Workspace.observe(&Workspace.scan/0, fn -> {:ok, counts} end)
  end

  defp tag(name, commit, at),
    do: %{tag: name, name: name, url: "https://example.test/#{name}", commit: commit, at: at}

  defp row(repository, tag),
    do: Enum.find(ReleaseHistory.of_repository(repository), &(&1.tag == tag))

  defp ticket(row, number), do: Enum.find(row.tickets, &(&1["number"] == number))

  defp linear!(issues) do
    tickets =
      for {number, body, labels, project} <- issues do
        Store.dump(
          %Issue{
            number: number,
            title: "Ticket #{number}",
            url: "https://example.test/#{number}",
            created_at: ~U[2026-12-01 10:00:00Z],
            body: body,
            labels: labels,
            project: project
          },
          %Finding{state: :new, rule: "not_started"}
        )
      end

    Repo.insert!(%Koba.Observer.Read{
      repository: "example/app",
      read_at: ~U[2026-12-20 10:00:00Z],
      tickets: tickets
    })
  end

  test "K100-AC1 a repository has its own tag pattern, and the pattern of the workspace is for the others" do
    config = Workspace.config()
    assert ReleaseHistory.pattern(config, "example/app") == "prod-*"
    assert ReleaseHistory.pattern(config, "example/tool") == "v*"
    assert ReleaseHistory.pattern(Map.delete(config, "flow"), "example/tool") == nil

    tags = [
      tag("prod-2", "c2", "2026-12-20T10:00:00Z"),
      tag("v1.0.0", "c1", "2026-12-10T10:00:00Z"),
      tag("nightly", "c0", "2026-12-09T10:00:00Z")
    ]

    read = fn _repository -> {:ok, %{releases: [], tags: tags}} end
    assert ReleaseHistory.observe(~w(example/app example/tool), read) == 0

    assert [%{tag: "prod-2", source: "tag", commit: "c2", name: "prod-2", url: url}] =
             ReleaseHistory.of_repository("example/app")

    assert url == "https://example.test/prod-2"
    assert [%{tag: "v1.0.0", source: "tag"}] = ReleaseHistory.of_repository("example/tool")
    assert [%{published_at: ~U[2026-12-20 10:00:00Z]}, _tool] = ReleaseHistory.list()
  end

  test "K100-AC2 Linear tickets with production tags, and the order of the sources of the area",
       %{tmp_dir: root} do
    clone = clone!(root, "app")
    first = git!(clone, ~w(rev-parse HEAD))
    commit!(clone, "feat(api): add the list\n\nRefs APP-7")
    commit!(clone, "fix(api): correct the date\n\nFixes APP-8")
    commit!(clone, "feat(api): add the filter\n\nRefs APP-9")
    commit!(clone, "docs: explain the page\n\nRefs APP-10")
    commit!(clone, "docs: explain the list\n\nRefs APP-11")
    commit!(clone, "docs: correct a word")
    second = main!(clone)
    commit!(clone, "feat: add the later work\n\nRefs APP-12")
    main!(clone)

    linear!([
      {"APP-7", "Parts: apps/web", ["Component:Mobile", "bug"], "Server"},
      {"APP-8", "Parts: apps/web", ["bug"], "Server"},
      {"APP-9", "", [], "Server"},
      {"APP-10", "", [], "Server"},
      {"APP-11", "", [], nil}
    ])

    scan!()

    tags = [
      tag("prod-1", first, "2026-12-10T10:00:00Z"),
      tag("prod-2", second, "2026-12-20T10:00:00Z"),
      tag("v0.1.0", second, "2026-12-20T10:00:00Z")
    ]

    read = fn "example/app" -> {:ok, %{releases: [], tags: tags}} end
    assert ReleaseHistory.observe(["example/app"], read) == 0

    release = row("example/app", "prod-2")
    assert %{source: "tag", previous: "prod-1", incomplete: []} = release
    assert row("example/app", "v0.1.0") == nil

    # The label, then the line `Parts:`, then the scope of a commit, then the project of Linear.
    assert %{"area" => "mobile", "kind" => "new", "title" => "Ticket APP-7"} =
             ticket(release, "APP-7")

    assert %{"area" => "apps/web", "kind" => "fixed"} = ticket(release, "APP-8")
    assert %{"area" => "api"} = ticket(release, "APP-9")
    assert %{"area" => "Server", "kind" => "other"} = ticket(release, "APP-10")
    assert %{"area" => nil} = ticket(release, "APP-11")
    assert [%{"title" => "Correct a word", "area" => nil}] = release.other

    assert {nil, [_no_area_ticket, _no_area_change]} =
             [release] |> ReleaseHistory.groups("area") |> List.last()

    assert [%{source: "waits", previous: "prod-2"} = waits] = ReleaseHistory.waiting()
    assert [%{"number" => "APP-12"}] = waits.tickets
    assert {:released, %{tag: "prod-2"}} = ReleaseHistory.first("example/app", "APP-7")
    assert ReleaseHistory.first("example/app", "APP-12") == :waits
    assert ReleaseHistory.first("example/app", "APP-99") == :none
  end

  test "K100-AC3 GitHub issues with GitHub Releases and version tags", %{tmp_dir: root} do
    clone = clone!(root, "tool")
    first = git!(clone, ~w(rev-parse HEAD))
    commit!(clone, "feat(web): add the page\n\nRefs #7")
    commit!(clone, "fix: correct the page\n\nFixes #8")
    commit!(clone, "chore: release v1.1.0")
    second = main!(clone)
    scan!()

    releases = [
      tag("v1.1.0", second, "2026-12-20T10:00:00Z") |> Map.put(:name, "Version 1.1.0"),
      tag("v1.0.0", first, "2026-12-10T10:00:00Z")
    ]

    # With a Release, Koba does not read the tags.
    tags = [tag("v0.9.0", first, "2026-12-01T10:00:00Z") | releases]
    read = fn "example/tool" -> {:ok, %{releases: releases, tags: tags}} end
    assert ReleaseHistory.observe(["example/tool"], read) == 0

    assert row("example/tool", "v0.9.0") == nil
    release = row("example/tool", "v1.1.0")

    assert %{source: "release", name: "Version 1.1.0", previous: "v1.0.0", commit: ^second} =
             release

    assert release.published_at == ~U[2026-12-20 10:00:00Z]
    assert release.url == "https://example.test/v1.1.0"

    # The label `component:*` is before the scope of the commit, and the label `bug` makes a correction.
    assert %{"area" => "server", "kind" => "new", "title" => "Seven", "pulls" => []} =
             ticket(release, "7")

    assert %{"area" => nil, "kind" => "fixed", "labels" => ["bug"]} = ticket(release, "8")
    # The commit of the version is not a change.
    assert release.other == []

    assert %{incomplete: [text]} = row("example/tool", "v1.0.0")
    assert text =~ "cannot find the release before"
    assert ReleaseHistory.waiting() == []
  end

  test "K100-AC4 an error of GitHub keeps the saved releases" do
    tags = [tag("v1.0.0", "c1", "2026-12-10T10:00:00Z")]

    assert ReleaseHistory.observe(["example/tool"], fn _ -> {:ok, %{releases: [], tags: tags}} end) ==
             0

    assert ReleaseHistory.observe(["example/tool", "no name"], fn _ -> {:error, :down} end) == 2
    assert [%{tag: "v1.0.0"}] = ReleaseHistory.of_repository("example/tool")
  end
end
