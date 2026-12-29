defmodule Koba.Upkeep.RulesTest do
  use ExUnit.Case, async: true

  alias Koba.Upkeep.Rules

  @good %{
    "schema_version" => 1,
    "board" => 5,
    "text_from" => ["example-owner"],
    "ignore" => %{"labels" => ["wontfix"], "authors" => [], "numbers" => [12]},
    "milestones" => [
      %{"name" => "Server v1", "labels" => ["component:server"], "about" => "The server"},
      %{"name" => "Tooling", "labels" => ["component:tooling"]}
    ],
    "labels" => [%{"one_of" => ["component:server", "component:tooling"]}],
    "status" => %{
      "missing" => "Todo",
      "work" => [%{"when" => "started", "from" => ["Todo"], "to" => "In Progress"}]
    },
    "stale" => %{"from" => ["In Progress"], "days" => 7, "to" => "Stale"},
    "assignee" => %{"remove_in" => ["Stale", "Blocked"]}
  }

  defp parse(map, statuses \\ %{}), do: Rules.parse(Jason.encode!(map), statuses)

  test "a good file, and one with only its version" do
    assert {:ok, rules} = parse(@good)
    assert rules["ignore"]["numbers"] == [12]

    assert {:ok, %{"milestones" => [], "text_from" => [], "board" => nil}} =
             parse(%{schema_version: 1})
  end

  test "a field of a milestone with null is the same as no field" do
    empty = %{"name" => "Server v1", "labels" => nil, "about" => nil}
    assert {:ok, rules} = parse(%{@good | "milestones" => [empty]})
    assert rules["milestones"] == [%{"name" => "Server v1", "labels" => [], "about" => ""}]
    assert {:ok, ^rules} = parse(%{@good | "milestones" => [%{"name" => "Server v1"}]})
  end

  test "the text for the file gives the same rules, and the digest changes with them" do
    {:ok, rules} = parse(@good)
    assert {:ok, ^rules} = rules |> Rules.encode() |> Rules.parse(%{})
    # The database gives the rules back from JSON.
    assert rules |> Jason.encode!() |> Jason.decode!() |> Rules.digest() == Rules.digest(rules)
    {:ok, other} = parse(%{@good | "text_from" => []})
    assert Rules.digest(other) != Rules.digest(rules)
    refute Rules.encode(elem(parse(%{schema_version: 1}), 1)) =~ "milestones"
  end

  test "K44-AC14 the error of a bad file names the field" do
    [server | _] = @good["milestones"]

    for {name, change} <- [
          {"schema_version", %{"schema_version" => 2}},
          {"colour", %{"colour" => "red"}},
          {"schedule", %{"schedule" => %{"every" => "day", "at" => "08:00"}}},
          {"board", %{"board" => "5"}},
          {"text_from", %{"text_from" => "me"}},
          {"ignore.numbers", %{"ignore" => %{"numbers" => ["12"]}}},
          {"ignore: unknown field \"titles\"", %{"ignore" => %{"titles" => []}}},
          {"milestones: item 1", %{"milestones" => [%{"labels" => []}]}},
          {"milestones: Server v1 is there twice", %{"milestones" => [server, server]}},
          {"milestones: Server v1: about", %{"milestones" => [%{server | "about" => 1}]}},
          {"milestones: Server v1: about", %{"milestones" => [%{server | "about" => false}]}},
          {"milestones: Server v1: labels", %{"milestones" => [%{server | "labels" => false}]}},
          {"labels: item 1: one_of", %{"labels" => [%{"one_of" => []}]}},
          {"status.missing", %{"status" => %{"missing" => 1}}},
          {"status.missing", %{"status" => %{"missing" => false}}},
          {"status.work: item 1: when",
           %{"status" => %{"work" => [%{"when" => "ready", "from" => ["Todo"], "to" => "A"}]}}},
          {"stale.days", %{"stale" => %{"from" => ["A"], "days" => 0, "to" => "Stale"}}},
          {"stale.to", %{"stale" => %{"from" => ["A"], "days" => 1}}},
          {"assignee.remove_in", %{"assignee" => %{"remove_in" => "Stale"}}},
          {"status needs board", %{"board" => nil}}
        ] do
      assert {:error, ".koba/board.json: " <> text} = parse(Map.merge(@good, change))
      assert text =~ name, "#{text} does not have #{name}"
    end

    assert {:error, text} = Rules.parse("{", %{})
    assert text =~ "not valid JSON"
    assert {:error, _} = Rules.parse("[]", %{})
  end

  test "K44-AC11 a status that means the end is an error in each place" do
    for {place, change} <- [
          {"status.missing", %{"status" => %{"missing" => "done"}}},
          {"status.work",
           %{
             "status" => %{
               "work" => [%{"when" => "on_main", "from" => ["Todo"], "to" => "Shipped"}]
             }
           }},
          {"status.work",
           %{
             "status" => %{"work" => [%{"when" => "on_main", "from" => ["Done"], "to" => "Todo"}]}
           }},
          {"stale", %{"stale" => %{"from" => ["Todo"], "days" => 7, "to" => "Done"}}},
          {"assignee.remove_in", %{"assignee" => %{"remove_in" => ["Shipped"]}}}
        ] do
      assert {:error, text} = parse(Map.merge(@good, change), %{"Shipped" => "Done"})
      assert text =~ place
      assert text =~ "means the end"
    end
  end
end
