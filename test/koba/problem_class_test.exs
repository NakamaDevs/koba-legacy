defmodule Koba.Work.ProblemClassTest do
  use ExUnit.Case, async: true

  alias Koba.Work.Problem

  defp attempt(fields),
    do:
      Map.merge(
        %{
          kind: "claude",
          state: "failed",
          message: nil,
          proof: %{"rex_launch" => "claimed"},
          handoff: nil,
          resume_at: nil,
          unanswered_at: nil
        },
        Map.new(fields)
      )

  test "#126 an agent that reports red tests has a failed check" do
    for message <- [
          "The step is not done: `mise run verify:related` is red. More than 160 tests fail.",
          "At least 8 tests in 3 of the 4 test files fail for other causes that are in the base.",
          "I fixed the one error. The tests will still fail in code this ticket did not change."
        ],
        kind <- ~w(claude fix) do
      failed = attempt(kind: kind, message: message, handoff: %{"result" => "failed"})
      assert Problem.class(failed) == "test"
    end

    # Without a handoff, Koba does not know how the agent ended.
    assert Problem.class(attempt(message: "The tests fail.")) == "unknown"
    # A handoff about something that is not a check stays as it was.
    other = attempt(message: "I cannot do this.", handoff: %{"result" => "failed"})
    assert Problem.class(other) == "unknown"
  end

  test "#126 a walkthrough that is missing or not correct is missing evidence" do
    missing =
      attempt(
        message: "The walkthrough docs/walkthroughs/7.md is missing. Write the file. No network.",
        handoff: %{"result" => "done"}
      )

    assert Problem.class(missing) == "evidence"
    wrong = attempt(message: "The walkthrough docs/walkthroughs/7.md is not correct. Correct it.")
    assert Problem.class(wrong) == "evidence"
  end

  test "#126 a held program that did not end has an unknown result, and no decision of the owner" do
    held =
      attempt(
        kind: "program",
        state: "waits",
        message: "The program did not end in 60 minutes. The program result is unknown.",
        proof: %{"recovery_hold" => true}
      )

    assert Problem.class(held) == "unknown"
    assert Problem.class(%{held | proof: %{}}) == "owner"

    assert Problem.class(%{held | proof: %{}, resume_at: ~U[2026-01-01 00:00:00Z]}) ==
             "infrastructure"
  end
end
