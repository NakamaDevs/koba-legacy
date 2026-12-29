defmodule Koba.CycleTest do
  use ExUnit.Case, async: true

  alias Koba.Cycle
  alias Koba.Tickets.Finding

  defp ticket(number, fields \\ []) do
    Map.merge(
      %{
        number: number,
        repository: "example/one",
        url: "https://example.test/#{number}",
        finding: %Finding{state: :new, rule: "not_started"},
        cycle: %{"source" => "status", "current" => true},
        priority: nil,
        due: nil,
        updated_at: nil,
        work: [],
        step: nil
      },
      Map.new(fields)
    )
  end

  defp numbers(tickets), do: Enum.map(tickets, & &1.number)

  test "K47-AC6 the priority, then the nearest date, then the newest change" do
    tickets = [
      ticket(1),
      ticket(2, priority: 2, due: ~D[2027-01-09]),
      ticket(3, priority: 2, due: ~D[2027-01-02]),
      ticket(4, priority: 2),
      ticket(5, priority: 1),
      ticket(6, updated_at: ~U[2026-12-27 08:00:00Z]),
      ticket(7, updated_at: ~U[2026-12-28 08:00:00Z]),
      ticket(8, due: ~D[2026-12-29]),
      ticket(9, priority: 1, finding: %Finding{state: :done, rule: "board_status"})
    ]

    assert tickets |> Cycle.sort(:priority) |> numbers() == [5, 3, 2, 4, 8, 7, 6, 1, 9]
    assert tickets |> Cycle.sort(:date) |> numbers() == [8, 3, 2, 5, 4, 7, 6, 1, 9]
  end

  test "K47-AC4 a tracker without a source keeps its tickets, and one without a board is out" do
    none = %{"source" => nil, "why" => "no_board"}
    active = %{"source" => "cycle", "name" => "Cycle 1", "current" => true}

    marked =
      Cycle.mark([
        ticket(1),
        ticket(2, cycle: none),
        ticket(1, repository: "example/two", cycle: none),
        ticket(2, repository: "example/two", cycle: nil),
        ticket("APP-1", cycle: %{active | "current" => false}),
        ticket("WEB-1", cycle: %{"source" => nil, "why" => "no_cycles"})
      ])

    assert Enum.map(marked, & &1.in_cycle) == [true, false, nil, nil, false, nil]
  end

  test "K53-AC4 a ticket whose board is not known stays, also when others have a board" do
    refused = %{"source" => nil, "why" => "no_access"}

    tickets =
      Cycle.mark([
        ticket(1),
        ticket(2, cycle: refused),
        ticket(3, cycle: %{"source" => nil, "why" => "no_board"})
      ])

    assert Enum.map(tickets, & &1.in_cycle) == [true, nil, false]
    assert tickets |> Cycle.show(:current) |> numbers() == [1, 2]
    assert Enum.map(Cycle.sources(tickets), & &1.source) == [%{"source" => "status"}, refused]
  end

  test "K47-AC5 an answer of the owner and an agent keep a ticket" do
    out = %{"source" => "status", "current" => false}
    finding = &%Finding{state: &1, rule: &2, waiting_for: &3}

    tickets =
      Cycle.mark([
        ticket(1, cycle: out),
        ticket(2, cycle: out, finding: finding.(:waiting_answer, "owner_action", :person)),
        ticket(3, cycle: out, finding: finding.(:building, "agent_step", :agent)),
        ticket(4, cycle: out, finding: finding.(:accepting, "board_status", :person)),
        ticket(5)
      ])

    assert tickets |> Cycle.show(:current) |> numbers() == [2, 3, 5]
    assert tickets |> Cycle.show(:all) |> numbers() == [1, 2, 3, 4, 5]
  end
end
