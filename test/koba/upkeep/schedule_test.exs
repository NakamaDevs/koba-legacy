defmodule Koba.Upkeep.ScheduleTest do
  use Koba.DataCase, async: false

  import Koba.BoardFixture

  alias Koba.{Tasks, Upkeep}
  alias Koba.Tasks.{Server, Watch}

  @daily %{"schedule" => %{"every" => "day", "at" => "09:00"}}

  defp tick(days) do
    send(Server, {:tick, DateTime.add(DateTime.utc_now(:second), days, :day)})
    _ = :sys.get_state(Server)
    settle!()
  end

  # As `Koba.Tasks.Watcher` does after each run.
  defp alerts,
    do: for(alert <- Watch.look(DateTime.utc_now()), alert.kind == "preview", do: alert)

  test "K44-AC16 the time makes a preview and one warning, and it changes nothing" do
    server!()

    github =
      github!([issue(1, labels: ["component:server"]), issue(2, milestone: "Tooling")],
        board: @daily
      )

    # The first look only writes down that Koba knows the time.
    assert tick(0) == nil
    assert %{state: "open", rows: [_]} = tick(2)
    assert [%{text: "1 change waits for you"}] = alerts()

    # The same rows give no second warning.
    tick(4)
    assert alerts() == []
    assert length(for(a <- Watch.open_alerts(), a.kind == "preview", do: a)) == 1

    # A new row gives a new one, and it takes the place of the old one.
    person(github, "I2", milestone: nil, labels: ["component:tooling"])
    assert %{rows: [_, _]} = tick(6)
    assert [%{text: "2 changes wait for you"}] = alerts()
    assert length(for(a <- Watch.open_alerts(), a.kind == "preview", do: a)) == 1
    assert changes(github) == []

    # An empty preview gives no warning, and closes the old one.
    person(github, "I1", milestone: "Server v1")
    person(github, "I2", milestone: "Tooling")
    assert %{state: "empty"} = tick(8)
    assert alerts() == []
    refute Enum.any?(Watch.open_alerts(), &(&1.kind == "preview"))
    assert changes(github) == []
  end

  defp open_previews, do: for(a <- Watch.open_alerts(), a.kind == "preview", do: a.text)

  test "K44-AC16 rows that come back open their warning again, without a second notification" do
    server!()
    github = github!([issue(1, labels: ["component:server"]), issue(2)], board: @daily)
    person(github, "I2", milestone: "Tooling")
    tick(0)
    tick(2)
    assert [_] = alerts()
    person(github, "I2", milestone: nil, labels: ["component:tooling"])
    tick(4)
    assert [%{text: "2 changes" <> _}] = alerts()
    person(github, "I2", milestone: "Tooling")
    tick(6)
    assert alerts() == []
    assert open_previews() == ["1 change waits for you"]

    # Also after an empty preview.
    person(github, "I1", milestone: "Tooling")
    tick(8)
    alerts()
    assert open_previews() == []
    person(github, "I1", milestone: nil)
    tick(10)
    assert alerts() == []
    assert open_previews() == ["1 change waits for you"]

    # When the owner closes it, it stays closed for these rows.
    [alert] = for a <- Watch.open_alerts(), a.kind == "preview", do: a
    Watch.dismiss(alert.id)
    tick(12)
    assert alerts() == []
    assert open_previews() == []
  end

  test "a preview of the button gives no warning, and a click closes one" do
    server!()
    github!([issue(1, labels: ["component:server"])], board: @daily)
    preview!()
    assert alerts() == []
    tick(0)
    preview = tick(2)
    assert [_] = alerts()
    assert :ok = Upkeep.leave_out(preview.id, "this computer")
    refute Enum.any?(Watch.open_alerts(), &(&1.kind == "preview"))
  end

  test "K44-AC16 work on an earlier run does not close the warning of a newer preview" do
    server!()
    labels = [labels: ["component:server"]]
    github = github!([issue(1, labels), issue(2, labels)], board: @daily)
    first = preview!()

    set(github,
      break: fn
        "mutation " <> _, _, 1 -> :down
        _, _, _ -> nil
      end
    )

    accept!(first, ["I1"])
    set(github, break: fn _, _, _ -> nil end)
    assert :ok = Upkeep.show_again("example/repo", "I2")
    tick(0)
    tick(2)
    assert [_] = alerts()
    waits = open_previews()

    assert :ok = Upkeep.rest(first.id, "this computer")
    settle!()
    assert alerts() == []
    assert open_previews() == waits

    assert :ok = Upkeep.take_back(first.id, "this computer")
    settle!()
    assert alerts() == []
    assert open_previews() == waits
  end

  test "without a time, only the owner starts it" do
    server!()
    github!([issue(1)])
    tick(0)
    assert tick(9) == nil
    assert Tasks.history("board:example/repo", 1) == {[], 0}
    assert Tasks.schedule_text(Upkeep.task("example/repo")) == "Only by hand"
  end
end
