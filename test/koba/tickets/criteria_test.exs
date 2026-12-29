defmodule Koba.Tickets.CriteriaTest do
  use ExUnit.Case, async: true

  alias Koba.Tickets.Criteria

  @stored "test/support/stored_runs.json" |> File.read!() |> Jason.decode!()

  defp texts(text), do: text |> Criteria.list() |> Enum.map(& &1["text"])

  test "K55-AC3: each point below the heading is a criterion, also one with a check" do
    text = """
    - [ ] Not a criterion, because there is a heading

    ## Acceptance criteria

    - [x] The page shows the state
    - [ ] The command shows
      the same state
      - also with JSON
    3. The queue waits

    ### Later

    * The notification has a number

    ## Not included

    - Another page
    """

    assert texts(text) == [
             "The page shows the state",
             "The command shows the same state also with JSON",
             "The queue waits",
             "The notification has a number"
           ]

    assert [%{"id" => "T1"}, %{"id" => "T2"} | _] = Criteria.list(text)
    assert texts(String.replace(text, "\n", "\r\n")) == texts(text)
  end

  test "K55-AC3: without the heading, each box is a criterion, and a text without boxes has none" do
    text = """
    ## Goal

    - A point
    - [ ] A box

    ```
    - [ ] An example
    ```
    <!-- - [ ] A comment -->
    1. [x] A box with a check
    """

    assert texts(text) == ["A box", "A box with a check"]
    assert texts("Make it better.\n\n- A point") == []
    assert Criteria.list(nil) == []
  end

  test "K55-AC5 and K55-AC6: the texts of #58 and #38 give their criteria" do
    assert [images, backup, owner] = texts(@stored["58"]["ticket"]["body"])
    assert images =~ "manual workflow"
    assert backup == "Each deploy makes a backup before the migration."
    assert owner =~ "signs in on the real server"

    assert [works, released, sentence, question] = texts(@stored["38"]["ticket"]["body"])

    assert works =~ "An agent works on the ticket Given a ticket with an active agent"
    assert released =~ "The work is released"
    assert sentence =~ ~s(Then the badge is not "waiting answer")
    assert question =~ "as before"
  end

  test "K55-AC21: a new text is later, and a check in its box changes nothing" do
    start = Criteria.list("- [ ] One\n- [ ] Two")
    now = Criteria.list("- [x] One\n- [ ] Two and more\n- [ ] Three")

    assert ["Two and more", "Three"] = Criteria.later(start, now) |> Enum.map(& &1["text"])
    assert ["One"] = Criteria.still(start, now) |> Enum.map(& &1["text"])
  end
end
