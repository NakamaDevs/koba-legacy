defmodule Koba.ClosedTicketTest do
  @moduledoc "A ticket that closes during its run. See `docs/specs/k90-one-true-state.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture, only: [agents!: 0, wait_until: 1]
  import Koba.ApiFixture

  alias Koba.{Board, Work}
  alias Koba.Work.{Attempts, Questions, Server}

  # `close!/1` gives this time to a closed ticket.
  @closed_at ~U[2026-12-25 10:00:00Z]
  @before DateTime.add(@closed_at, -60)

  setup do
    if not Application.get_env(:koba, :durable_steps), do: start_supervised!(Koba.Jido)
    %{root: agents!()}
  end

  # The server looked at all runs after this.
  defp look! do
    Server.closed_tickets()
    :sys.get_state(Server)
  end

  defp closed!(number) do
    observe!([issue(99)])
    close!(number)
    look!()
  end

  defp state(number) do
    {:ok, ticket} = Board.ticket("example/repo", number)
    work = %{active: Work.active(), asking: Work.asking()}
    Board.with_agent(ticket, work).finding.state
  end

  test "K55-AC19 a run that waits ends, its questions close, and its record stays" do
    observe!(for number <- 1..2, do: issue(number))
    tries = [{7, "claude", "done", said("Good.")}]
    run = run!(1, [mode: "steps", state: "waits", step: 7], tries)
    ask!(run)
    single = run!(2, state: "waits", step: 7, message: "Which color?")
    closed!(1)

    ended = Work.get(run.id)
    assert %{state: "ended", ticket_closed_at: @closed_at, finished_at: %DateTime{}} = ended
    assert Work.phase(ended, []) == :closed
    assert Questions.open(run) == []
    assert [%{state: "closed", closed_by: "ticket"}] = Questions.all(run)
    assert [%{handoff: %{"summary" => "Good."}}] = Attempts.list(run)
    assert state(1) == :done
    # Ticket 2 is not in the list of the open ones, and not in the list of the closed ones.
    assert %{state: "waits", ticket_closed_at: nil} = Work.get(single.id)
    assert {:error, "The ticket closed" <> _} = Work.say(ended, "", "Go on")
  end

  test "K55-AC19 a run that failed keeps its error, and the ticket is done" do
    observe!([issue(1)])
    fields = [mode: "steps", state: "failed", step: 11, message: "It broke", finished_at: @before]
    run = run!(1, fields, [{11, "claude", "failed", []}])
    closed!(1)

    assert %{state: "failed", message: "It broke", ticket_closed_at: @closed_at} =
             Work.get(run.id)

    assert state(1) == :done
  end

  test "K55-AC19 a program that works goes on" do
    observe!([issue(1)])
    run = run!(1, [mode: "steps", step: 9], [{9, "program", "working", []}])
    closed!(1)
    assert %{state: "working", ticket_closed_at: nil, finished_at: nil} = Work.get(run.id)
    refute state(1) == :done
  end

  test "K55-AC19 a run whose own push closed the ticket does its last steps" do
    observe!([issue(1)])
    ended = DateTime.add(@closed_at, -20)
    push = {12, "program", "done", [started_at: @before, finished_at: ended]}
    run = run!(1, [mode: "steps", state: "waits", step: 15, started_at: @before], [push])
    closed!(1)
    # The owner still tests the result, so the ticket shows its run.
    assert %{state: "waits", ticket_closed_at: nil} = Work.get(run.id)
    refute state(1) == :done

    # After its last step, nothing goes on.
    Work.update(Work.get(run.id), step: 20, left_open: [%{"id" => "T1", "text" => "It works"}])
    look!()
    assert %{state: "ended", ticket_closed_at: @closed_at} = Work.get(run.id)
    assert state(1) == :done
  end

  test "K55-AC19 a push long before the end of the ticket did not close it" do
    observe!([issue(1)])
    long = DateTime.add(@closed_at, -3600)
    push = {12, "program", "done", [started_at: long, finished_at: DateTime.add(long, 30)]}
    run = run!(1, [mode: "steps", state: "waits", step: 15, started_at: long], [push])
    closed!(1)
    assert %{state: "ended"} = Work.get(run.id)
  end

  test "K55-AC19 when the ticket opens again, the run stays ended and a new one can start" do
    observe!([issue(1)])
    run = run!(1, [mode: "steps", state: "waits", step: 7], [{7, "claude", "done", []}])
    closed!(1)
    observe!([issue(1)])
    look!()
    assert %{state: "ended", ticket_closed_at: @closed_at} = Work.get(run.id)
    refute state(1) == :done
    assert {:ok, ticket} = Board.ticket("example/repo", 1)
    assert Work.of(Work.active(), ticket) == nil
  end

  test "K55-AC19 the tabs of a closed ticket stay, so that the owner can read them", context do
    observe!([issue(1)])
    fields = [mode: "steps", state: "waits", step: 7, place: "rex", session: "session:1"]
    run = run!(1, fields, [{7, "claude", "done", [window: "w2", block: "block:t2"]}])
    closed!(1)
    wait_until(fn -> Work.get(run.id).state == "ended" end)
    log = Path.join(context.root, "rex.log")
    refute File.exists?(log) and File.read!(log) =~ ~r/^(kill|session)/m
  end
end
