defmodule Koba.CleanupTest do
  use Koba.DataCase, async: false

  alias Koba.{Cleanup, Pulls}

  defp item(number, changes \\ %{}) do
    Map.merge(
      %{
        "repository" => "example/repo",
        "number" => number,
        "branch" => "feat/GH-#{number}",
        "folder" => ".worktrees/GH-#{number}",
        "commits" => 0,
        "changes" => 0,
        "in_use" => false,
        "kb" => 1000,
        "build_kb" => 400
      },
      changes
    )
  end

  defp closed(numbers) do
    for n <- numbers,
        do: %{
          "repository" => "example/repo",
          "number" => n,
          "title" => "T#{n}",
          "url" => "https://example.test/#{n}",
          "closed_at" => "2026-12-20T10:00:00Z"
        }
  end

  defp observe(items, numbers),
    do: Cleanup.observe(fn -> %{items: items, shared: []} end, fn -> {:ok, closed(numbers)} end)

  test "K5-AC1 only closed tickets with leftovers, the largest first" do
    :ok = observe([item(1), item(2, %{"kb" => 9000}), item(7), item(nil)], [1, 2, 3])
    report = Cleanup.report()

    assert Enum.map(report.tickets, & &1.number) == [2, 1]
    assert [%{repository: "example/repo", items: [%{"number" => nil}]}] = report.other
    assert report.closed == 3
    assert report.safe_kb == 10_000
  end

  test "K5-AC2 to K5-AC4 the verdict" do
    verdict = fn change ->
      :ok = observe([item(1), item(1, change)], [1])
      hd(Cleanup.report().tickets).verdict
    end

    assert verdict.(%{}) == {:safe, []}
    assert verdict.(%{"commits" => 2}) == {:check, ["2 commits not in main"]}

    assert verdict.(%{"commits" => 2, "bases" => ["dev", "main"]}) ==
             {:check, ["2 commits not in dev or main"]}

    assert verdict.(%{"changes" => 1}) == {:check, ["1 changed file"]}
    assert verdict.(%{"commits" => nil}) == {:check, ["Git gave no answer"]}
    assert verdict.(%{"changes" => nil}) == {:check, ["Git gave no answer"]}
    assert verdict.(%{"in_use" => nil}) == {:check, ["use is not known"]}

    assert verdict.(%{"in_use" => true, "changes" => 1}) ==
             {:in_use, ["a program runs in it", "1 changed file"]}
  end

  defp pull(number, changes) do
    Map.merge(
      %{
        "number" => number,
        "title" => "Synthetic change",
        "url" => "https://example.test/pull/#{number}",
        "draft" => false,
        "branch" => "x",
        "base" => "main",
        "updated_at" => DateTime.to_iso8601(DateTime.utc_now()),
        "merged_at" => nil,
        "conflict" => false,
        "review" => nil,
        "checks" => nil,
        "closes" => []
      },
      changes
    )
  end

  defp pulls(repository, pulls),
    do: :ok = Pulls.observe([repository], fn _, _ -> {:ok, pulls} end)

  test "K39-AC7 a closed ticket with an open pull request, without any leftover" do
    :ok = observe([], [1, 2, 3])
    merged = %{"branch" => "GH-3", "merged_at" => DateTime.to_iso8601(DateTime.utc_now())}

    pulls("example/repo", [
      pull(11, %{"branch" => "fix/GH-1-x"}),
      pull(12, %{"branch" => "fix/GH-1-y", "draft" => true}),
      pull(13, merged),
      pull(14, %{"branch" => "GH-4"})
    ])

    assert [%{number: 1, repository: "example/repo", title: "T1", pulls: pulls}] =
             Cleanup.open_pulls([], [])

    assert Enum.map(pulls, &{&1.number, &1.state}) == [{11, :open}, {12, :draft}]
    assert Cleanup.open_pulls(["example/two"], []) == []

    # The ticket is open again, and the list of the closed ones is older.
    open = %Koba.Tickets.Ticket{
      number: 1,
      title: "T1",
      url: "https://example.test/1",
      finding: nil
    }

    assert Cleanup.open_pulls([], [open]) == []

    pulls("example/repo", [])
    assert Cleanup.open_pulls([], []) == []
  end

  test "K39-AC7 a ticket of Linear in two repositories gives one warning" do
    closed =
      for name <- ~w(shop server) do
        %{
          "repository" => "example-org/#{name}",
          "number" => "EX-12",
          "title" => "Synthetic",
          "url" => "https://example.test/EX-12",
          "closed_at" => "2026-12-20T10:00:00Z"
        }
      end

    :ok = Cleanup.observe(fn -> %{items: [], shared: []} end, fn -> {:ok, closed} end)
    pulls("example-org/shop", [pull(5, %{"title" => "EX-12: synthetic"})])
    assert [%{number: "EX-12", pulls: [%{number: 5}]}] = Cleanup.open_pulls([], [])
  end

  test "K39-AC7 Koba asks Linear for the numbers on this disk and in the open pull requests" do
    item = %{item("EX-1") | "repository" => "example-org/shop"}
    :ok = Cleanup.observe(fn -> %{items: [item, item(7)], shared: []} end, fn -> {:ok, []} end)
    at = DateTime.to_iso8601(DateTime.utc_now())

    pulls("example-org/server", [
      pull(1, %{"branch" => "fix/ex-12-a", "title" => "UTF-8 and EX-13"}),
      pull(2, %{"branch" => "GH-9"}),
      pull(3, %{"branch" => "ex-14", "merged_at" => at})
    ])

    assert Enum.sort(Cleanup.linear(["EX"])) == [
             {"example-org/server", "EX-12"},
             {"example-org/server", "EX-13"},
             {"example-org/shop", "EX-1"}
           ]

    assert Cleanup.linear([]) == [{"example-org/shop", "EX-1"}]
  end

  test "an error of GitHub keeps the last closed tickets" do
    :ok = observe([item(1)], [1])

    assert {:error, :down} =
             Cleanup.observe(fn -> %{items: [item(1)], shared: []} end, fn -> {:error, :down} end)

    assert [%{number: 1}] = Cleanup.report().tickets
  end

  test "there is an empty report before the first read" do
    assert %{tickets: [], shared: [], read_at: nil} = Cleanup.report()
  end

  test "K6-AC4 the same number in two repositories stays apart" do
    other = %{item(1) | "repository" => "example/two"}
    :ok = observe([item(1), other], [1])
    assert [%{repository: "example/repo", items: [_]}] = Cleanup.report().tickets
    assert Cleanup.report(["example/two"]).tickets == []
    assert [_] = Cleanup.report(["Example/Repo"]).tickets
  end
end
