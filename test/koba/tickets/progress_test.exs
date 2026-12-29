defmodule Koba.Tickets.ProgressTest do
  use ExUnit.Case, async: true

  alias Koba.Tickets.{Finding, Progress}

  defp work(commits, changes), do: %{"commits" => commits, "changes" => changes}

  defp number(status, work \\ [], on_main? \\ false),
    do: Progress.at(status, work, if(on_main?, do: place(:main, "main"))).number

  defp place(kind, name), do: %{kind: kind, name: name, from: :pulls}

  test "there are 20 steps, from the backlog to published" do
    assert length(Progress.steps()) == 20
    assert hd(Progress.steps()) == {1, "Backlog"}
    assert List.last(Progress.steps()) == {20, "Published and reported"}
  end

  test "K4-AC1 a board status names its step, also when there is other evidence" do
    expected = %{
      "Needs spec" => 3,
      "Awaiting decision" => 4,
      "Account setup" => 4,
      "Budget approval" => 4,
      "In review" => 10,
      "Push queue" => 12,
      "Automated testing" => 14,
      "Manual testing" => 15,
      "Awaiting release" => 16,
      "Awaiting deploy" => 17,
      "Deploy hold" => 17,
      "Approval process" => 18,
      "In QA" => 19,
      "Done" => 20
    }

    for {status, step} <- expected do
      assert {status, number(status, [work(3, 0)], true)} == {status, step}
    end
  end

  test "K4-AC2 Git gives the step when the board does not name one" do
    assert number("Todo") == 1
    # A commit in main can only mention a ticket that nobody started.
    assert number("Todo", [], true) == 1
    assert number("Todo", [work(0, 21)]) == 7
    assert number("Todo", [work(5, 4)]) == 8

    for status <- ["In Progress", "Blocked", "Waiting on issue", "Stale", "Credential lock"] do
      assert number(status) == 6
      assert number(status, [work(0, 0)]) == 6
      assert number(status, [], true) == 13
      assert number(status, [work(0, 1)], true) == 7
      assert number(status, [work(0, 2), work(1, 0)], true) == 8
    end
  end

  test "a step that still waits does not say that it is complete" do
    names =
      for status <- ["Manual testing", "Awaiting release", "Deploy hold", "Approval process"],
          do: Progress.at(status, [], place(:main, "main")).name

    assert names == ["Test by a person", "Release", "Deploy", "Store approval"]
  end

  test "K4-AC3 a step has a reason" do
    assert Progress.at("Manual testing", [], nil).reason ==
             "The board status is Manual testing."

    assert Progress.at("Todo", [work(1, 0)], nil).reason =~ "1 commit"
    assert Progress.at("Blocked", [], place(:main, "main")).reason =~ "main"
  end

  test "K4-AC4 an unknown status has no step" do
    assert Progress.at("New status", [work(1, 1)], place(:main, "main")) == nil
  end

  test "K11 the stage of the merged work gives the step" do
    at = &Progress.at("In Progress", [], place(&1, &2))
    assert %{number: 12, reason: reason} = at.(:branch, "dev")
    assert reason =~ "on dev"
    assert at.(:shared, "integration/x").number == 12
    assert at.(:other, "feature/x").number == 12
    assert at.(:gone, "dev").reason =~ "no longer on dev"
    assert at.(:main, "main").number == 13
    assert at.(:production, "prod-*").number == 19
    # The board names a step, and local work is stronger.
    assert Progress.at("Awaiting deploy", [], place(:production, "prod-*")).number == 17
    assert Progress.at("In Progress", [work(1, 0)], place(:production, "prod-*")).number == 8
  end

  defp pull(state, fields \\ %{}) do
    Map.merge(
      %{
        repository: "example-org/shop",
        number: 5,
        state: state,
        reasons: [],
        signs: [],
        url: "https://example.test/pull/5",
        at: ~U[2026-12-20 08:00:00Z]
      },
      fields
    )
  end

  test "K39-AC3 an open pull request gives the step" do
    for status <- ["In Progress", "Todo", "Blocked", nil] do
      at = &Progress.at(status, [work(2, 1)], place(:main, "main"), &1).number
      assert {status, at.([pull(:open)])} == {status, 10}
      assert at.([pull(:stuck, %{reasons: ["failed check"]})]) == 10
      assert at.([pull(:draft)]) == 8
      # The slowest open part decides.
      assert at.([pull(:open), pull(:draft)]) == 8
      # These do not say that work is open.
      assert at.([pull(:merged), pull(:not_found)]) == 8
    end

    assert Progress.at("In Progress", [], nil, [pull(:draft)]).number == 8
    assert Progress.at("Manual testing", [], nil, [pull(:open)]).number == 15
    assert Progress.at("New status", [], nil, [pull(:open)]) == nil
  end

  test "K39-AC3 the reason names the pull request and its signs" do
    reason = &Progress.at("In Progress", [], nil, &1).reason

    assert reason.([pull(:open)]) ==
             "The pull request example-org/shop #5 is ready for review."

    assert reason.([pull(:open, %{signs: ["approved", "checks passed"]})]) ==
             "The pull request example-org/shop #5 (approved, checks passed) is ready for review."

    assert reason.([pull(:draft, %{reasons: ["failed check"]}), pull(:open, %{number: 6})]) ==
             "The pull request example-org/shop #5 (failed check) is a draft."

    assert reason.([pull(:stuck, %{reasons: ["conflict"]}), pull(:open, %{number: 6})]) ==
             "The pull requests example-org/shop #5 (conflict), example-org/shop #6 are ready for review."
  end

  @unknown %Finding{state: :unknown, rule: "no_rule_matched"}

  defp finding(work, place, pulls, finding \\ @unknown, status \\ "In Progress"),
    do: Progress.finding(finding, status, work, place, pulls)

  test "K39-AC1 the evidence gives the state" do
    for {work, place, pulls, state} <- [
          {[work(0, 1)], nil, [], :building},
          {[work(1, 0)], nil, [], :building},
          {[], nil, [pull(:draft)], :building},
          {[], nil, [pull(:open)], :verifying},
          {[], place(:branch, "dev"), [], :verifying},
          {[], place(:main, "main"), [], :verifying},
          {[], place(:production, "prod-*"), [], :accepting}
        ] do
      found = finding(work, place, pulls)
      # A change that is in production waits for the check of step 19 (#75).
      waits = if state == :accepting, do: :check
      assert {found.state, found.rule, found.waiting_for} == {state, "work_evidence", waits}
      assert found.quote == Progress.at("In Progress", work, place, pulls).reason
    end

    # A pull request has a date and an address, and local work has none.
    assert %{since: ~U[2026-12-20 08:00:00Z], source_url: "https://example.test/pull/5"} =
             finding([work(1, 0)], nil, [pull(:open)])

    assert %{since: nil, source_url: nil} = finding([work(1, 0)], nil, [])
    assert finding([], nil, []) == @unknown
    assert finding([work(0, 0)], nil, [pull(:not_found)]) == @unknown
    assert finding([work(1, 0)], nil, [], @unknown, nil).state == :building
  end

  test "K39-AC2 the text and the board are stronger than the evidence" do
    waits = %Finding{state: :waiting_answer, rule: "owner_action", waiting_for: :person}
    assert finding([work(1, 0)], nil, [pull(:open)], waits) == waits
    blocked = %Finding{state: :blocked, rule: "board_status"}
    assert finding([work(1, 0)], nil, [pull(:open)], blocked, "Blocked") == blocked
    strange = %Finding{state: :unknown, rule: "unknown_board_status"}
    assert finding([work(1, 0)], nil, [pull(:open)], strange, "New status") == strange
  end

  test "K6 a ticket with no board status gets its step from Git" do
    assert number(nil) == 1
    assert number(nil, [work(0, 1)]) == 7
    assert number(nil, [work(1, 0)], true) == 8
    assert number(nil, [], true) == 13
  end
end
