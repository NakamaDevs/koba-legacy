defmodule Koba.BoardTest do
  use ExUnit.Case, async: true

  alias Koba.Board
  alias Koba.Tickets.{Finding, Progress}
  alias Koba.Work.Run

  @at ~U[2026-12-26 10:00:00Z]
  @text %Finding{state: :waiting_answer, rule: "owner_action", quote: "x", waiting_for: :person}

  defp ticket(finding \\ @text, step \\ 6),
    do: %{
      repository: "Example/repo",
      number: 1,
      finding: finding,
      criteria: [],
      step: Progress.step(step, "Synthetic")
    }

  defp run(state, step),
    do: %Run{repository: "example/repo", number: "1", state: state, step: step, changed_at: @at}

  defp work(run, asking \\ []) do
    id = {"example/repo", "1"}
    asks = %{run: run, questions: asking, texts: ["Which format?"]}
    active = if run.finished_at, do: %{}, else: %{id => run}
    %{active: active, asking: if(asking == [], do: %{}, else: %{id => asks})}
  end

  defp state(work, ticket \\ ticket()) do
    finding = Board.with_agent(ticket, work).finding
    {finding.state, finding.waiting_for}
  end

  test "K1-AC9 the step of an agent that works decides" do
    for {steps, state} <- [
          {1..5, :clarifying},
          {6..9, :building},
          {10..14, :verifying},
          {[15, 19, 20], :accepting},
          {16..18, :releasing}
        ],
        step <- steps do
      # The step of the ticket is the further one, as on the page.
      assert {step, state(work(run("working", step)), ticket(@text, 1))} ==
               {step, {state, :agent}}
    end

    assert state(work(run("starting", nil))) == {:building, :agent}
    assert state(work(run("working", nil)), %{ticket() | step: nil}) == {:clarifying, :agent}
  end

  test "K1-AC9 only an open question of the agent is waiting answer" do
    unknown = ticket(%Finding{state: :unknown, rule: "no_rule_matched"})
    assert state(work(run("waits", 7), [:question]), unknown) == {:waiting_answer, :person}
    assert state(work(run("asks", 7)), unknown) == {:waiting_answer, :person}

    # Koba started again, and the question is still open.
    interrupted = %{run("interrupted", 7) | finished_at: @at}
    assert state(work(interrupted, [:question]), unknown) == {:waiting_answer, :person}

    finding = Board.with_agent(unknown, work(run("waits", 7), [:question])).finding
    assert finding.quote == "The agent has an open question."
    assert finding.since == @at
  end

  test "K1-AC14 an agent that stopped waits for a person, and at step 20 the criteria decide" do
    assert state(work(run("waits", 11))) == {:verifying, :person}
    assert state(work(run("waits", 15))) == {:accepting, :person}
    assert state(work(run("failed", 7))) == {:building, :person}
    assert state(work(%{run("waits", 20) | left_open: []})) == {:done, nil}
    # K55: without a proof for each criterion, the end of the steps is not the end of the ticket.
    open = [%{"id" => "T1", "text" => "It works", "reason" => "No proof"}]
    assert state(work(%{run("waits", 20) | left_open: open})) == {:run_ended_ticket_open, :person}
    assert state(work(run("waits", 20))) == {:run_ended_ticket_open, :person}
  end

  test "K1-AC10 a ticket that is done stays done" do
    done = ticket(%Finding{state: :done, rule: "board_status"}, 20)
    assert state(work(run("waits", 11)), done) == {:done, nil}
    assert state(work(run("waits", 11), [:question]), done) == {:done, nil}
  end

  defp waiting(tickets, work \\ %{active: %{}, asking: %{}}) do
    board = %{tickets: tickets, repositories: [%{name: "Example/repo"}, %{name: "Example/two"}]}
    Board.with_agents(board, work)
  end

  defp item(number, assigned, priority, day, fields \\ %{}) do
    finding = %{@text | since: DateTime.new!(Date.new!(2026, 12, day), ~T[08:00:00])}

    ticket(finding)
    |> Map.merge(%{
      number: number,
      url: "https://example.test/#{number}",
      assigned: assigned,
      priority: priority,
      due: nil
    })
    |> Map.merge(fields)
  end

  test "K39-AC8 mine first, then the priority, then the date" do
    tickets = [
      item(1, :other, 1, 1),
      item(2, :nobody, nil, 2),
      item(3, :nobody, 2, 9),
      item(4, :me, 4, 3),
      item(5, :me, 1, 8),
      item(6, :me, nil, 1),
      item(7, :me, 1, 7),
      # A read of an older Koba does not have it.
      item(8, nil, nil, 1),
      %{item(9, :me, 1, 1) | finding: %Finding{state: :new, rule: "not_started"}}
    ]

    found = waiting(tickets).waiting
    assert Enum.map(found, & &1.number) == [7, 5, 4, 6, 3, 8, 2, 1]

    assert found |> Enum.map(& &1.whose) |> Enum.uniq() == [:me, :nobody, nil, :other]
  end

  test "K39-AC8 the question of an agent is for the owner of this Koba" do
    asks = work(run("waits", 7), [:question])
    tickets = [item(2, :me, nil, 1), item(1, :other, 1, 2)]

    assert [%{number: 1, whose: :agent}, %{number: 2, whose: :me}] =
             waiting(tickets, asks).waiting
  end

  test "K39-AC9 a ticket with work in two repositories is there one time" do
    one = item("EX-12", :me, 2, 1)
    two = %{one | repository: "Example/two"}
    board = waiting([one, two, item(3, :me, 3, 1)])

    assert [%{number: "EX-12", repositories: ["Example/repo", "Example/two"]}, %{number: 3}] =
             board.waiting

    # The card of each repository still counts it.
    assert Enum.map(board.repositories, & &1.waiting) == [2, 1]
  end

  test "a ticket without an agent keeps its state" do
    assert Board.with_agent(ticket(), %{active: %{}, asking: %{}}) == ticket()
  end
end
