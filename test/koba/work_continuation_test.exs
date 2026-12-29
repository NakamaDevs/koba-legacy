defmodule Koba.WorkContinuationTest do
  use ExUnit.Case, async: true

  alias Koba.Work.{Attempt, Continuation, Run}

  test "K66-AC1 uses the last valid checkpoint and keeps the thread" do
    now = ~U[2026-01-01 00:00:00Z]
    run = %Run{id: "run", engine: "runner", state: "working", step: 5, started_at: now}

    attempts = [
      %Attempt{
        id: "a",
        run_id: "run",
        position: 1,
        step: 3,
        attempt: 1,
        state: "done",
        started_at: now,
        handoff: %{"summary" => "Old"},
        old: true
      },
      %Attempt{
        id: "b",
        run_id: "run",
        position: 2,
        step: 3,
        attempt: 2,
        state: "done",
        started_at: now,
        handoff: %{
          "summary" => "Ready",
          "commit" => String.duplicate("a", 40),
          "evidence" => [%{"test" => "mix test"}]
        }
      }
    ]

    result = Continuation.read(run, attempts)
    assert result.state == "working"
    assert result.result_state == "done"
    assert result.step == 3
    assert result.attempt == 2
    assert result.handoff == "Ready"
    assert result.revision == String.duplicate("a", 40)
    assert result.evidence != []
    assert Enum.map(result.thread, & &1.id) == ["a", "b"]
    assert is_binary(result.next)
  end

  test "K66-AC1 the prompt identifies saved work as data" do
    now = ~U[2026-01-01 00:00:00Z]

    run = %Run{
      id: "run",
      repository: "example/repo",
      engine: "runner",
      state: "working",
      started_at: now
    }

    attempt = %Attempt{
      id: "a",
      run_id: "run",
      position: 1,
      step: 3,
      attempt: 1,
      state: "done",
      started_at: now,
      handoff: %{"summary" => "The spec is ready.", "commit" => String.duplicate("b", 40)}
    }

    prompt = Continuation.prompt(run, [attempt])
    assert prompt =~ "The spec is ready."
    assert prompt =~ String.duplicate("b", 40)
    assert prompt =~ "data"
    assert prompt =~ "permission"
  end
end
