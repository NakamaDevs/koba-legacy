defmodule Koba.DeliveryTest do
  use ExUnit.Case, async: true

  alias Koba.Delivery

  @now ~U[2026-12-29 08:00:00Z]

  defp ticket(n, priority, state, current \\ true) do
    %{
      repository: "example/app",
      number: n,
      url: "https://example.test/issues/#{n}",
      title: "Task #{n}",
      priority: priority,
      due: nil,
      updated_at: nil,
      assigned: :me,
      in_cycle: current,
      finding: %{state: state, waiting_for: nil},
      work: [],
      step: nil
    }
  end

  test "K60-AC1 a cycle is distinct from a missing cycle, a completed ticket and other work" do
    first = ticket(2, 1, :blocked)

    tickets = [
      ticket(1, 1, :building),
      first,
      %{first | repository: "example/other"},
      ticket(3, 3, :stale),
      ticket(4, 1, :new, false),
      ticket(5, 1, :new, nil),
      ticket(6, 1, :done),
      ticket(7, nil, :new),
      ticket(8, 1, :new, nil)
    ]

    result = Delivery.cycle(tickets)
    assert %{total: 5, active: 1, attention: 2, unknown: 2} = result.counts
    assert Enum.map(result.priorities, & &1.number) == [2, 1, 3, 7]
    assert hd(result.priorities).next =~ "block"
    assert Delivery.cycle([]).counts.total == 0
  end

  defp draft(n, days) do
    %{
      "number" => n,
      "url" => "https://example.test/pull/#{n}",
      "title" => "Change #{n}",
      "draft" => true,
      "updated_at" => DateTime.to_iso8601(DateTime.add(@now, -days, :day))
    }
  end

  test "K60-AC2 measure age at the read and expose a stale or absent read" do
    read = %{
      repository: "example/app",
      read_at: @now,
      pulls: [
        draft(1, 14),
        Map.put(draft(2, 30), "assignee", "example"),
        draft(3, 13),
        Map.put(draft(4, 32), "merged_at", "2026-12-29T00:00:00Z"),
        Map.put(draft(5, 16), "draft", false),
        Map.put(draft(6, 15), "updated_at", nil)
      ]
    }

    result = Delivery.drafts([read], DateTime.add(@now, 2, :day))
    assert [%{number: 2, days: 30, assignee: "example"}, %{number: 1, days: 14}] = result.items
    assert %{read_at: @now, unknown: 1, stale: true, total: 2} = result.counts
    assert Delivery.drafts([read], @now).counts.stale == false
    assert Delivery.drafts([], @now).counts.read_at == nil
  end

  test "K60-AC3 a long list keeps a deterministic order" do
    tickets = for n <- 1_000..1//-1, do: ticket(n, 2, :new)
    result = Delivery.cycle(tickets)
    assert result.counts.total == 1_000
    assert Enum.map(Enum.take(result.priorities, 3), & &1.number) == [1, 2, 3]
  end

  test "K60-AC5 route typed decisions separately from ordinary work" do
    item = ticket(2, 1, :waiting_answer)
    asking = fn reason -> %{{"example/app", "2"} => %{questions: [%{reason: reason}]}} end

    read = fn reason ->
      Delivery.work(
        [item],
        asking.(reason),
        %{show: :current, order: :priority},
        %{"view" => "decisions"},
        ~D[2026-12-29]
      )
    end

    assert read.("product_choice").count == 1
    assert read.("cost_or_public").count == 1
    assert read.("koba:limit").count == 0
    assert read.("release_without_evidence").count == 0
    assert read.(nil).count == 0
  end

  test "K82-AC2 an explicit stop stays separate from failed work" do
    latest = %{{"example/app", "2"} => %{step: 8, state: "stopped"}}

    page =
      Delivery.work(
        [ticket(2, 1, :building)],
        %{},
        %{show: :current, order: :priority},
        %{},
        ~D[2026-12-29],
        latest
      )

    assert [%{failed: false, stopped: true, views: views}] = page.rows
    refute "attention" in views
    refute "active" in views
  end
end
