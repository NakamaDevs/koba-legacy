defmodule Koba.S119CapacityReasonTest do
  use ExUnit.Case, async: true

  alias Koba.Work.{Capacity, Heavy, Queue, QueueLine, Run}

  defp facts(measure, options \\ []) do
    setting = %{place: "rex", server: nil, heavy_steps: options[:places]}

    %{
      setting: setting,
      capacity: Capacity.summary(measure, {setting.heavy_steps, 60}, [], []),
      failed: MapSet.new(),
      stop: nil,
      busy: %{},
      repositories: %{},
      done?: fn _, _ -> true end
    }
  end

  defp line(name, server \\ nil) do
    options = if server, do: %{"place" => "rex", "server" => server}, else: %{}
    %QueueLine{repository: "example/#{name}", number: "1", due: "today", options: options}
  end

  test "K61-AC4 a limit of one ticket names its cause" do
    calm = %{cores: 8, processor: 10, load: 1.0}

    for {measure, words} <- [
          {%{processor: nil, load: nil, age: 20}, "no recent CPU reading"},
          {Map.put(calm, :stale, true), "no recent CPU reading"},
          {Map.put(calm, :disk, :warning), "disk space is low"},
          {Map.put(calm, :memory, :warning), "memory is low"},
          {Map.put(calm, :duration_ms, 4_000), "responds slowly"}
        ] do
      assert [{_, nil}, {_, reason}] = Queue.plan([line("one"), line("two")], facts(measure))
      assert Queue.text(reason) =~ words
      assert Queue.step_text(9, reason) =~ words
      assert Queue.held(reason) == "capacity"
    end
  end

  test "K61-AC4 a heavy step names the reading that limits it" do
    run = &%Run{id: &1, repository: "example/repo", number: &1}
    working = [{run.("1"), 9}]
    low = %{cores: 8, processor: 10, load: 1.0, disk: :warning}
    reason = Heavy.reason(run.("2"), low, working, [], {nil, 60})
    text = Heavy.text(12, reason)
    assert text =~ "disk space is low"
    assert text =~ "example/repo #1 is first."
    assert {:places, _} = Heavy.reason(run.("2"), low, working, [], {1, 60})
  end

  test "an explicit limit of one ticket stays the reason" do
    measure = %{processor: nil, load: nil}
    lines = [line("one"), line("two")]
    assert [{_, nil}, {_, {:places, 1}}] = Queue.plan(lines, facts(measure, places: 1))
  end

  test "K61-AC9 a full disk here leaves a server free, and its limit names the server" do
    measure = %{cores: 8, processor: 10, load: 1.0, disk: :critical}
    lines = [line("one"), line("two", "mini"), line("three", "mini"), line("four", "other")]
    plan = Queue.plan(lines, facts(measure))
    assert [{:capacity, :disk}, nil, reason, nil] = Enum.map(plan, &elem(&1, 1))
    assert Queue.text(reason) == "Waits for a place on mini. Its limit is 1 ticket."
    assert Queue.held(reason) == "capacity"
  end
end
