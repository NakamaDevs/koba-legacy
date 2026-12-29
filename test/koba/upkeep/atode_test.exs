defmodule Koba.Upkeep.AtodeTest do
  @moduledoc """
  The 45 open issues and pull requests of Atode that got a milestone by hand on 2026-12-28. The saved list has
  only the number, the kind, the labels, and this milestone. It is public.
  """
  use ExUnit.Case, async: true

  alias Koba.Upkeep.{Proposal, Rules}

  @items "test/support/atode_items.json" |> File.read!() |> Jason.decode!()

  # Each component of Atode, and the milestone that has its work.
  @milestones %{
    "component:cli" => "CLI v1",
    "component:desktop" => "Desktop app v1",
    "component:extension" => "Chrome extension v1",
    "component:infra" => "Infra v1",
    "component:mobile" => "Mobile app v1",
    "component:server" => "Server v1",
    "component:tooling" => "Tooling and setup",
    "component:web" => "Web app v1"
  }

  test "K44-AC18 exactly one component label gives the milestone of the owner, as sure" do
    milestones = for {label, name} <- @milestones, do: %{"name" => name, "labels" => [label]}
    {:ok, rules} = Rules.parse(Jason.encode!(%{schema_version: 1, milestones: milestones}), %{})

    items =
      for item <- @items do
        item
        |> Map.take(~w(number kind labels))
        |> Map.merge(%{
          "id" => "#{item["number"]}",
          "milestone" => nil,
          "status" => nil,
          "assignees" => []
        })
        |> Map.merge(%{"board_item" => nil, "author" => "example-owner"})
      end

    source = %{
      items: items,
      milestones: for({_, name} <- @milestones, do: %{"id" => name, "name" => name}),
      labels: for({label, _} <- @milestones, do: %{"id" => label, "name" => label}),
      board: nil
    }

    facts = Map.new(items, &{&1["number"], %{state: nil, active?: false, at: nil}})
    %{rows: rows, missing: []} = Proposal.new(source, rules, facts, ~U[2026-12-28 12:00:00Z])
    owner = Map.new(@items, &{&1["number"], &1["milestone"]})
    sure = Enum.filter(rows, & &1.sure)

    assert {length(rows), length(sure)} == {45, 15}
    assert Enum.count(@items, &(&1["kind"] == "issue")) == 34

    one =
      for item <- @items,
          Enum.count(item["labels"], &(&1 =~ "component:")) == 1,
          do: item["number"]

    assert Enum.map(sure, & &1.item["number"]) == one
    for row <- sure, do: assert(row.after == [owner[row.item["number"]]])
  end
end
