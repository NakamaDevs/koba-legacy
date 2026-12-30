defmodule Koba.StallsTest do
  @moduledoc "Each stall has a kind, a cause, the next actor, and a deadline (#132)."
  use Koba.DataCase, async: false

  alias Koba.Work.{Attempt, Run, Stalls}

  @now ~U[2026-06-10 12:00:00Z]

  defp run!(number, fields \\ []) do
    Repo.insert!(
      struct!(
        %Run{
          id: Ecto.UUID.generate(),
          repository: "example/stalls",
          number: number,
          title: "Search",
          place: "rex",
          mode: "steps",
          state: "working",
          clone: "/synthetic/repo",
          folder: ".worktrees/GH-#{number}",
          branch: "feat/GH-#{number}",
          started_at: ~U[2026-06-10 08:00:00Z],
          changed_at: ~U[2026-06-10 08:00:00Z]
        },
        fields
      )
    )
  end

  defp attempt!(run, fields) do
    Repo.insert!(
      struct!(
        %Attempt{
          run_id: run.id,
          position: 1,
          step: 9,
          attempt: 1,
          kind: "program",
          started_at: ~U[2026-06-10 09:00:00Z]
        },
        fields
      )
    )
  end

  defp one(kind, number) do
    stalls = Stalls.list(now: @now, repository: "example/stalls")
    assert [stall] = Enum.filter(stalls, &(&1.kind == kind and &1.number == number))
    assert stall.cause not in [nil, ""]
    assert stall.actor not in [nil, ""]
    assert %DateTime{} = stall.deadline
    stall
  end

  test "a check that failed is a stall, and Koba corrects it" do
    run = run!("1")

    attempt!(run,
      state: "failed",
      proof: %{},
      message: "The tests failed.",
      finished_at: ~U[2026-06-10 11:50:00Z]
    )

    stall = one("check", "1")
    assert stall.cause == "The tests failed."
    assert stall.actor == "Koba"
    assert stall.deadline == ~U[2026-06-10 12:20:00Z]
    refute stall.late
  end

  test "a failed check without the time of its end has a deadline from its start" do
    run = run!("2")
    attempt!(run, state: "failed", proof: %{"refused" => true})

    stall = one("check", "2")
    assert stall.actor == "Owner"
    assert stall.deadline == ~U[2026-06-11 09:00:00Z]
  end

  test "evidence that is missing is a stall" do
    run = run!("3")

    attempt!(run,
      step: 12,
      state: "returned",
      proof: %{"missing" => [%{"name" => "test", "step" => 7, "text" => "No test for K1-AC1."}]},
      finished_at: ~U[2026-06-10 11:00:00Z]
    )

    stall = one("test", "3")
    assert stall.cause == "No test for K1-AC1."
    assert stall.actor == "Koba"
    assert stall.next =~ "step 7"
    assert stall.deadline == ~U[2026-06-10 11:30:00Z]
    assert stall.late
  end

  test "a limit of the model is a stall until the time that the model gave" do
    run = run!("4")

    attempt!(run,
      step: 7,
      kind: "claude",
      state: "waits",
      message: "The limit ends at 14:00.",
      resume_at: ~U[2026-06-10 14:00:00Z]
    )

    stall = one("quota", "4")
    assert stall.actor == "Koba"
    assert stall.deadline == ~U[2026-06-10 14:00:00Z]
  end

  test "a step that the queue holds for the account has a deadline" do
    run!("5", held: "quota", queued_step: 7, queued_at: ~U[2026-06-10 10:00:00.000000Z])

    stall = one("quota", "5")
    assert stall.cause =~ "step 7 waits"
    assert DateTime.compare(stall.deadline, ~U[2026-06-11 10:00:00Z]) == :eq
  end

  test "a node without an answer goes to the owner after the time of Koba" do
    early = run!("6")

    attempt!(early,
      step: 7,
      kind: "claude",
      state: "working",
      unanswered_at: ~U[2026-06-10 11:58:00Z]
    )

    late = run!("7")

    attempt!(late,
      step: 7,
      kind: "claude",
      state: "working",
      unanswered_at: ~U[2026-06-09 18:00:00Z]
    )

    assert %{actor: "Koba", deadline: ~U[2026-06-10 12:03:00Z], late: false} = one("node", "6")

    stall = one("node", "7")
    assert stall.actor == "Owner"
    assert stall.next =~ "page of the ticket"
    assert stall.deadline == ~U[2026-06-10 18:05:00Z]
  end

  test "a stale draft pull request has a deadline" do
    draft = %{
      repository: "example/stalls",
      number: 8,
      url: "https://example.test/pull/8",
      title: "Draft",
      days: 30,
      read_at: @now,
      assignee: nil,
      next: "Finish the draft or close it"
    }

    stalls = Stalls.list(now: @now, drafts: [draft], repository: "example/stalls")
    assert [stall] = Enum.filter(stalls, &(&1.kind == "draft"))
    assert stall.deadline == ~U[2026-06-01 12:00:00Z]
    assert stall.late

    assert [%{deadline: %DateTime{}}] =
             Stalls.list(
               now: @now,
               drafts: [%{draft | read_at: nil}],
               repository: "example/stalls"
             )
             |> Enum.filter(&(&1.kind == "draft"))
  end
end
