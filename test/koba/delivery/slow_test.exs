defmodule Koba.Delivery.SlowTest do
  @moduledoc "The finder of slow delivery (#54). The data is synthetic."
  use Koba.DataCase, async: true

  alias Koba.Delivery.Slow
  alias Koba.Work.{Attempt, Run}

  @start ~U[2026-12-20 10:00:00Z]
  @commit String.duplicate("a", 40)

  defp attempt(step, kind, state, minutes, from, more \\ %{}) do
    Map.merge(
      %{
        step: step,
        kind: kind,
        state: state,
        model: nil,
        cost: 0.5,
        started_at: DateTime.add(@start, from * 60),
        finished_at: DateTime.add(@start, (from + minutes) * 60),
        commit: nil,
        programs: []
      },
      more
    )
  end

  defp check(step, state, minutes, from, commit \\ @commit),
    do:
      attempt(step, "program", state, minutes, from, %{
        commit: commit,
        programs: ["mise run verify"]
      })

  defp run(number, attempts, minutes \\ 60) do
    %{
      id: "run-#{number}",
      repository: "example/app",
      number: to_string(number),
      started_at: @start,
      finished_at: DateTime.add(@start, minutes * 60),
      attempts: attempts
    }
  end

  test "a check that ran two times for one commit is the first finding, with its time" do
    runs = [
      run(1, [
        attempt(7, "claude", "done", 10, 0),
        check(9, "done", 9, 10),
        check(12, "done", 8, 19),
        check(14, "done", 14, 27, String.duplicate("b", 40))
      ])
    ]

    report = Slow.build(runs, [], 1)
    assert [project] = report.projects

    assert [%{program: "mise run verify", commit: @commit, times: 2, steps: [12], seconds: 480}] =
             project.repeated

    assert [first | _] = report.findings
    assert first.kind == "repeated_check"
    assert first.repository == "example/app"
    assert first.title == "`mise run verify` ran 2 times for the same commit"
    assert first.numbers =~ "The repeats used 8 min."
    assert first.numbers =~ "commit aaaaaaaa, 2 times"
    assert first.saves_a_week == 480
    assert first.correction =~ "one time for each commit"
  end

  test "a failed check that then passed for the same commit is a finding, and one check is none" do
    runs = [run(1, [check(9, "failed", 5, 0), check(9, "done", 9, 5)])]
    assert [%{second_try: [%{times: 1, seconds: 300}], repeated: []}] = Slow.numbers(runs)
    assert [%{kind: "second_try", seconds: 300}] = Slow.build(runs, [], 1).findings

    assert Slow.build([run(2, [check(9, "done", 9, 0)])], [], 1).findings == []
  end

  test "a test that fails and then passes without a change is not reliable" do
    name = "test/a_test.exs: test K1-AC1 it waits"

    history = [
      %{
        "repository" => "example/app",
        "content" => "c1",
        "started" => 1,
        "seconds" => 500,
        "failed" => [name, "test/b_test.exs: test always"]
      },
      %{
        "repository" => "example/app",
        "content" => "c1",
        "started" => 2,
        "seconds" => 480,
        "failed" => ["test/b_test.exs: test always"]
      },
      # Other files: a correction can be the cause, so this proves nothing.
      %{
        "repository" => "example/app",
        "content" => "c2",
        "started" => 3,
        "seconds" => 470,
        "failed" => []
      }
    ]

    assert Slow.unreliable(history) == [
             %{repository: "example/app", test: name, times: 1, seconds: 500}
           ]

    assert [%{kind: "unreliable_tests", numbers: numbers}] = Slow.build([], history, 1).findings
    assert numbers =~ name
  end

  test "there are at most 5 findings, and the largest gain is first" do
    other = fn name, minutes ->
      %{
        run(name, [check(9, "done", 9, 0), check(12, "done", minutes, 9)])
        | repository: "example/#{name}"
      }
    end

    runs =
      for {name, minutes} <- [a: 3, b: 30, c: 5, d: 8, e: 2, f: 20, g: 1],
          do: other.(name, minutes)

    findings = Slow.build(runs, [], 1).findings
    assert length(findings) == 5

    assert Enum.map(findings, & &1.repository) ==
             ~w(example/b example/f example/d example/c example/a)
  end

  test "a proposal that removes a check, a test, or an approval is refused" do
    for text <- [
          "Remove the check of step 14.",
          "Skip the slow tests in a ticket.",
          "Merge without an approval of a person.",
          "Turn off the hook of the push."
        ] do
      assert {:error, reason} = Slow.safe?(text)
      assert reason =~ "Koba refuses this proposal"
    end

    assert Slow.safe?("Run the program one time for each commit.") == :ok

    # No finding of Koba is such a proposal.
    runs = [
      run(1, [
        check(9, "failed", 5, 0),
        check(9, "done", 9, 5),
        check(12, "done", 8, 14),
        attempt(4, "owner", "done", 30, 22),
        attempt(1, "claude", "done", 2, 52, %{model: "claude-opus-4"})
      ])
    ]

    history = [
      %{
        "repository" => "example/app",
        "content" => "c",
        "started" => 1,
        "seconds" => 9,
        "failed" => ["t"]
      },
      %{
        "repository" => "example/app",
        "content" => "c",
        "started" => 2,
        "seconds" => 9,
        "failed" => []
      }
    ]

    findings = Slow.build(runs, history, 1).findings

    assert Enum.sort(Enum.map(findings, & &1.kind)) ==
             ~w(repeated_check second_try small_task_large_model unreliable_tests waits_for_a_person)

    for finding <- findings, do: assert(Slow.safe?(finding.correction) == :ok)
  end

  test "a comparison needs 5 runs on each side, and says faster, the same, or slower" do
    assert %{result: "not enough runs", runs_before: 4, runs_after: 5} =
             Slow.compare([9, 9, 9, 9], [1, 1, 1, 1, 1])

    assert %{result: "faster", before: 540, after: 300, runs_before: 5, runs_after: 6} =
             Slow.compare([500, 540, 540, 560, 900], [280, 290, 300, 300, 310, 320])

    assert %{result: "the same"} = Slow.compare(List.duplicate(100, 5), List.duplicate(95, 5))
    assert %{result: "slower"} = Slow.compare(List.duplicate(100, 5), List.duplicate(111, 5))
  end

  test "the report reads the runs and the attempts of the database, and the proof compares two times" do
    now = ~U[2026-12-29 12:00:00Z]

    insert = fn number, day, minutes ->
      started = DateTime.new!(day, ~T[08:00:00])

      run =
        Repo.insert!(%Run{
          id: Ecto.UUID.generate(),
          repository: "example/app",
          number: to_string(number),
          title: "Synthetic",
          place: "headless",
          mode: "steps",
          clone: "/tmp/none",
          folder: ".",
          branch: "main",
          started_at: started,
          finished_at: DateTime.add(started, minutes * 60),
          changed_at: started
        })

      for {step, position, from} <- [{9, 1, 0}, {12, 2, minutes}] do
        Repo.insert!(%Attempt{
          run_id: run.id,
          position: position,
          step: step,
          attempt: 1,
          kind: "program",
          state: "done",
          proof: %{
            "commit" => @commit <> to_string(number),
            "programs" => [%{"program" => "mise run verify"}]
          },
          started_at: DateTime.add(started, from * 60),
          finished_at: DateTime.add(started, (from + 9) * 60)
        })
      end
    end

    for number <- 1..5, do: insert.(number, ~D[2026-12-20], 60)
    for number <- 6..10, do: insert.(number, ~D[2026-12-27], 30)
    # A run with one agent and no steps is other work.
    Repo.insert!(%Run{
      id: Ecto.UUID.generate(),
      repository: "example/app",
      number: "99",
      title: "Synthetic",
      place: "headless",
      mode: "single",
      clone: "/tmp/none",
      folder: ".",
      branch: "main",
      started_at: ~U[2026-12-27 08:00:00Z],
      changed_at: ~U[2026-12-27 08:00:00Z]
    })

    report = Slow.report(now: now, tests: [])
    assert report.runs == 10

    assert [%{repository: "example/app", runs: 10, finished: 10, repeated: repeated}] =
             report.projects

    assert length(repeated) == 10
    assert [%{kind: "repeated_check", seconds: 5400}] = report.findings
    assert Slow.report(now: now, tests: [], repository: "example/other").runs == 0

    assert %{result: "faster", before: 3600, after: 1800, runs_before: 5, runs_after: 5} =
             Slow.proof("EXAMPLE/app", ~D[2026-12-25], nil, now)

    # The same step took the same time, so only equal work is compared.
    assert %{result: "the same", before: 540, after: 540} =
             Slow.proof("example/app", ~D[2026-12-25], 9, now)

    assert %{result: "not enough runs"} = Slow.proof("example/app", ~D[2026-12-28], nil, now)
  end

  test "the draft of a ticket has the number before and the goal" do
    [finding] =
      Slow.build([run(1, [check(9, "done", 9, 0), check(12, "done", 8, 9)])], [], 1).findings

    source = Slow.source(finding, ~U[2026-12-29 12:00:00Z])
    assert source.key == "slow:example/app:repeated_check:2026-53"
    assert source.repository == "example/app"

    assert source.title ==
             "Make the delivery faster: `mise run verify` ran 2 times for the same commit"

    assert source.text =~ "Now: 1 commits had the same check more than one time."
    assert source.text =~ "Goal: save 8 min each week."
    assert source.text =~ "No check, no test, and no approval goes away."
    assert source.path == "/slow"
  end
end
