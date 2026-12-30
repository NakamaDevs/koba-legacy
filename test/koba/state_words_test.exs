defmodule Koba.StateWordsTest do
  @moduledoc "Each kind of state has its plain words in one function, and no page shows the name of a state (#75)."
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias Koba.Delivery.Check
  alias Koba.Planner.Item
  alias Koba.Tasks.Run

  test "a run of a task has words for each state" do
    assert Run.text("failed") == "error"
    assert Run.text("problem") == "found a problem"
    assert Run.text("tried") == "dry run"
    assert Run.text("done") == "done"
    assert Run.text("a_new_state") == "a new state"
    assert Run.text(nil) == ""
  end

  test "the mark of a state on a page uses the same words" do
    html = render_component(&KobaWeb.CoreComponents.task_state/1, state: "failed")
    assert html =~ Run.text("failed")
    refute html =~ ">failed<"
  end

  test "an item of a plan has words for each state" do
    assert Item.text("draft") == "Draft"
    assert Item.text("writes") == "Koba makes the ticket"
    assert Item.text("unsure") == "not sure"
    assert Item.text("backlog") == "Backlog"
    assert Item.text("todo") == "Todo"
    assert Item.text(nil) == ""
  end

  test "a look at a destination has words for each state" do
    assert Check.text("verified") == "Verified"
    assert Check.text("failed") == "Failed"
    assert Check.text("pending") == "Not verified yet"
    assert Check.text(nil) == ""
  end
end
