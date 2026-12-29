defmodule Koba.Upkeep.ProposalTest do
  use Koba.DataCase, async: false

  import Koba.BoardFixture

  alias Koba.Upkeep.{Proposal, Rules, Source}

  @now ~U[2026-12-28 12:00:00Z]

  defp source(items, options \\ []) do
    rules = parse(options[:rules] || %{})
    github = [rules: rules, github: options[:github] || []]

    if pid = Process.get(:github) do
      stop_supervised!(Agent)
      refute Process.alive?(pid)
    end

    Process.put(:github, github!(items, github))
    {:ok, source} = Source.all("example/repo", rules)
    {source, rules}
  end

  defp parse(changes) do
    {:ok, rules} = changes |> rules() |> Jason.encode!() |> Rules.parse(%{})
    rules
  end

  defp propose({source, rules}, facts \\ %{}) do
    all = Map.new(source.items, &{&1["number"], %{state: nil, active?: false, at: nil}})
    facts = Map.merge(all, facts, fn _, one, two -> Map.merge(one, two) end)
    Proposal.new(source, rules, facts, @now)
  end

  defp row(proposal, number, key),
    do: Enum.find(proposal.rows, &(&1.item["number"] == number and &1.key == key))

  @status %{
    "milestones" => [],
    "status" => %{
      "missing" => "Todo",
      "work" => [%{"when" => "started", "from" => ["Todo"], "to" => "In Progress"}]
    },
    "stale" => %{"from" => ["In Progress"], "days" => 7, "to" => "Stale"},
    "assignee" => %{"remove_in" => ["Stale", "Blocked"]}
  }

  test "one label gives a sure milestone, and a milestone of a person stays" do
    items = [
      issue(1, labels: ["Component:Server"]),
      issue(2, labels: ["component:server"], milestone: "Tooling"),
      issue(3, labels: ["component:server"], state: "CLOSED")
    ]

    assert %{rows: [row]} = propose(source(items))
    assert %{before: [], after: ["Server v1"], sure: true, mark: nil, rule: "milestones"} = row
    assert row.reason =~ "component:server"
    assert Proposal.selected?(row)
  end

  test "K44-AC5 the same issue gets a different value from different rules" do
    issue = issue(1, labels: ["component:server"])
    [one] = propose(source([issue])).rows
    other = [%{"name" => "Tooling", "labels" => ["component:server"]}]
    [two] = propose(source([issue], rules: %{"milestones" => other})).rows
    assert {one.after, two.after} == {["Server v1"], ["Tooling"]}
  end

  test "K44-AC9 labels of two milestones or of none are not sure, and the model selects" do
    items = [
      issue(1, labels: ["component:server", "component:tooling"]),
      issue(2),
      issue(3, author: "a-stranger")
    ]

    {source, _} = all = source(items)
    rows = propose(all).rows
    assert [[_, _], [_, _], nil] = Enum.map(rows, & &1.ask)

    answers = %{
      {"I1", "milestone"} => {:ok, "Tooling", "It is about the build"},
      {"I2", "milestone"} => {:ok, nil, "The text is empty"}
    }

    [one, two, three] = Proposal.answered(rows, answers, source)
    assert %{after: ["Tooling"], sure: false} = one
    assert one.reason =~ "Its labels lead to Server v1 and Tooling"
    assert one.reason =~ "It is about the build"
    assert %{after: nil, sure: false} = two
    assert two.reason =~ "No label leads to a milestone"
    assert %{after: nil} = three
    assert three.reason =~ "not in text_from"
    refute Enum.any?([one, two, three], &Proposal.selected?/1)

    [failed | _] = Proposal.answered(rows, %{{"I1", "milestone"} => {:error, "It broke"}}, source)
    assert failed.after == nil and failed.reason =~ "It broke"
  end

  test "K44-AC10 a row that replaces or removes a value has a mark and is not selected" do
    items = [issue(1), issue(2, status: "Blocked", assignees: ["ana"]), issue(3, status: nil)]
    facts = %{1 => %{state: "started"}}
    proposal = propose(source(items, rules: @status), facts)

    assert %{before: ["Todo"], after: ["In Progress"], mark: "replaces", sure: true} =
             one = row(proposal, 1, "status")

    assert %{before: ["ana"], after: [], mark: "removes", needs: nil} =
             two = row(proposal, 2, "assignee")

    assert %{before: [], after: ["Todo"], mark: nil} = three = row(proposal, 3, "status")
    assert Enum.map([one, two, three], &Proposal.selected?/1) == [false, false, true]
  end

  test "K44-AC17 open work, no activity, and an assignee that goes with the status" do
    items =
      [issue(1), issue(2, status: "In Progress", assignees: ["ana"])] ++
        for n <- 3..5, do: issue(n, status: "In Progress")

    facts = %{
      1 => %{state: "started"},
      2 => %{at: ~U[2026-12-21 12:00:00Z]},
      # One second less than 7 days.
      3 => %{at: ~U[2026-12-21 12:00:01Z]},
      4 => %{at: ~U[2026-12-01 12:00:00Z], active?: true}
    }

    proposal = propose(source(items, rules: @status), facts)
    assert row(proposal, 1, "status").after == ["In Progress"]
    assert %{after: ["Stale"], rule: "stale"} = stale = row(proposal, 2, "status")
    assert stale.reason =~ "2026-12-21"
    assert %{after: [], needs: "status"} = row(proposal, 2, "assignee")
    assert length(proposal.rows) == 3
  end

  test "an empty status sees the state of the work in the same preview" do
    all = source([issue(1, status: nil)], rules: @status)

    assert [%{before: [], after: ["In Progress"], mark: nil}] =
             propose(all, %{1 => %{state: "started"}}).rows
  end

  test "K44-AC12 a value that GitHub does not have is named, and its row cannot be selected" do
    rules = %{
      "milestones" => [%{"name" => "Moon v1", "labels" => ["bug", "component:moon"]}],
      "status" => %{"missing" => "Waiting"},
      "labels" => [%{"one_of" => ["area:none"]}]
    }

    proposal = propose(source([issue(1, labels: ["bug"], status: nil)], rules: rules))
    assert length(proposal.rows) == 3
    refute Enum.any?(proposal.rows, &(&1.possible or Proposal.selected?(&1)))

    assert proposal.missing == [
             %{"field" => "milestone", "name" => "Moon v1"},
             %{"field" => "label", "name" => "component:moon"},
             %{"field" => "label", "name" => "area:none"},
             %{"field" => "status", "name" => "Waiting"}
           ]
  end

  test "labels, ignored items, and items that are not on the board" do
    group = [%{"one_of" => ["component:server", "component:tooling"]}, %{"one_of" => ["bug"]}]
    ignore = %{"labels" => ["Bug"], "authors" => ["dependabot[bot]"], "numbers" => [4]}
    rules = Map.merge(@status, %{"labels" => group, "ignore" => ignore})

    items = [
      issue(1, on_board: false, status: nil),
      issue(2, labels: ["bug"]),
      pull(3, author: "dependabot"),
      issue(4)
    ]

    proposal = propose(source(items, rules: rules))
    assert proposal.off_board == [1]

    assert [
             %{key: "label:1", after: nil, ask: [_, _]},
             %{key: "label:2", after: ["bug"], sure: false, possible: true} = only
           ] = proposal.rows

    # The only label of a group is there already, and the owner selects it.
    refute Proposal.selected?(only)
  end

  test "the counts now and after" do
    {source, _} =
      all = source([issue(1, labels: ["component:server"]), issue(2, milestone: "Tooling")])

    now = Proposal.counts(source)

    assert Proposal.counts(now, propose(all).rows, "milestone") == [
             {"Server v1", 0, 1},
             {"Tooling", 1, 1},
             {"", 1, 0}
           ]

    assert Proposal.counts(now, [], "status") == [{"Todo", 2, 2}]
  end
end
