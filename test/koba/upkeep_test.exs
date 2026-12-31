defmodule Koba.UpkeepTest do
  @moduledoc "The preview of a board. See `docs/specs/k44-keep-the-board-current.md`."
  use Koba.DataCase, async: false

  import Koba.BoardFixture

  alias Koba.{Tasks, Upkeep}
  alias Koba.Upkeep.Proposal

  @server ["component:server"]

  setup do
    server!()
    :ok
  end

  test "K44-AC1 a preview has a row for each change, with its counts, and writes nothing" do
    github =
      github!([
        issue(1, labels: @server),
        issue(2, labels: @server),
        issue(3, labels: ["component:tooling"]),
        issue(4, milestone: "Tooling")
      ])

    preview = preview!()
    assert preview.state == "open"

    assert [
             %{
               field: "milestone",
               before: [],
               after: ["Server v1"],
               sure: true,
               rule: "milestones"
             } = row,
             %{after: ["Server v1"]},
             %{after: ["Tooling"]}
           ] = preview.rows

    assert row.item["url"] == "https://github.com/example/repo/issues/1"
    assert row.reason =~ "component:server"

    assert Proposal.counts(preview.counts, preview.rows, "milestone") ==
             [{"Server v1", 0, 2}, {"Tooling", 1, 2}, {"", 3, 0}]

    assert Proposal.counts(preview.counts, preview.rows, "status") == [{"Todo", 4, 4}]
    assert requests(github) != []
    assert changes(github) == []
    # A text of an item stays on GitHub. The database has only its digest.
    refute inspect(preview.rows) =~ "Text of"

    # The page of the task has the steps, and nothing was started for the change.
    {[run], 1} = Tasks.history("board:example/repo", 5)

    assert {run.state, run.steps["preview"]["text"], run.steps["run"]} ==
             {"done", "3 changes", nil}
  end

  test "K44-AC4 after a complete run, the next preview is empty, and a left out row comes back" do
    github =
      github!([issue(1, labels: @server), issue(2, labels: @server), issue(3, labels: @server)])

    preview!() |> accept!(["I1"])
    assert ["I2", "I3"] = "example/repo" |> Upkeep.left_out() |> Enum.map(& &1.item_id)
    assert %{state: "empty", rows: []} = preview!()

    # A new value of the field.
    person(github, "I2", milestone: "Tooling")
    assert preview!().rows == []
    person(github, "I2", milestone: nil)
    assert [%{item: %{"id" => "I2"}}] = preview!().rows

    # New rules. They decide about the third one again.
    set(github, files: %{".koba/board.json" => Jason.encode!(rules(%{"text_from" => []}))})
    preview = preview!()
    assert ["I2", "I3"] = Enum.map(preview.rows, & &1.item["id"])
    assert Upkeep.left_out("example/repo") == []

    # The owner can leave out all, and ask for one again.
    assert :ok = Upkeep.leave_out(preview.id, "this computer")
    assert Upkeep.current("example/repo").state == "left_out"
    assert preview!().state == "empty"
    assert :ok = Upkeep.show_again("example/repo", "I3")
    assert [%{item: %{"id" => "I3"}}] = preview!().rows
    assert [{"updateIssue", _}] = changes(github)
  end

  test "K44-AC4 a left out change does not hide another change of the same field" do
    status = %{
      "missing" => "Todo",
      "work" => [%{"when" => "started", "from" => ["Todo"], "to" => "In Progress"}]
    }

    stale = %{"from" => ["Todo"], "days" => 7, "to" => "Stale"}
    old = "2026-01-01T10:00:00Z"
    item = issue(1, milestone: "Tooling", created_at: old, status_at: old)
    # The pull request has new activity.
    now = DateTime.to_iso8601(DateTime.utc_now(:second))
    pull = pull(2, milestone: "Tooling", closes: [1], committed_at: now, status: "In Progress")
    github = github!([item, pull], rules: rules(%{"status" => status, "stale" => stale}))
    preview = preview!()
    assert [%{rule: "status.work", after: ["In Progress"]}] = preview.rows
    assert :ok = Upkeep.leave_out(preview.id, "this computer")
    assert preview!().rows == []

    # Without open work, the same status is stale.
    person(github, "P2", state: "CLOSED")
    assert [%{rule: "stale", after: ["Stale"], before: ["Todo"]}] = preview!().rows
  end

  @work %{
    "missing" => "Todo",
    "work" => [%{"when" => "started", "from" => ["Todo"], "to" => "In Progress"}]
  }
  @old "2026-01-01T10:00:00Z"

  # An issue in Todo with an open pull request, both without activity since January.
  defp quiet_work!(rules, changes \\ []) do
    fields = [milestone: "Tooling", created_at: @old, status_at: @old]
    pull = pull(2, fields ++ [closes: [1], committed_at: @old, status: "Blocked"])
    github!([issue(1, fields ++ changes), pull], rules: rules(Map.put(rules, "status", @work)))
  end

  defp leave_out!(preview), do: :ok = Upkeep.leave_out(preview.id, "this computer")

  test "K44-AC4 a left out status lets the next rule decide, and both stay out" do
    quiet_work!(%{"stale" => %{"from" => ["Todo"], "days" => 7, "to" => "Stale"}})
    preview = preview!()
    assert [%{rule: "status.work", after: ["In Progress"]}] = preview.rows
    leave_out!(preview)

    # The pull request is still open.
    preview = preview!()
    assert [%{rule: "stale", before: ["Todo"], after: ["Stale"]}] = preview.rows
    leave_out!(preview)

    # The second one does not bring the first one back.
    for _ <- 1..2, do: assert(preview!().rows == [])
    assert [_, _] = Upkeep.left_out("example/repo")
    assert :ok = Upkeep.show_again("example/repo", "I1")
    assert [%{rule: "status.work"}] = preview!().rows
  end

  test "K44-AC4 without the left out status, the rule for the assignee sees the one that stays" do
    remove = %{"assignee" => %{"remove_in" => ["Todo", "In Progress"]}}
    github = quiet_work!(remove, assignees: ["ann"])
    preview = preview!()
    assert [%{key: "status"}, %{key: "assignee", needs: "status"}] = preview.rows
    leave_out!(preview)

    preview = preview!()
    assert [%{key: "assignee", needs: nil, reason: "An item in Todo" <> _}] = preview.rows
    leave_out!(preview)
    assert preview!().rows == []

    # The owner left out this change for In Progress too.
    person(github, "I1", status: "In Progress")
    assert preview!().rows == []
  end

  test "K44-AC4 K44-AC12 a row that needs a status that GitHub does not have is not left out" do
    items = [
      issue(1, labels: @server),
      issue(3, status: "In Progress", assignees: ["ann"], milestone: "Tooling")
    ]

    rules =
      rules(%{
        "stale" => %{"from" => ["In Progress"], "days" => 7, "to" => "Stale"},
        "assignee" => %{"remove_in" => ["Stale"]}
      })

    statuses = [{"s-Todo", "Todo"}, {"s-In Progress", "In Progress"}]
    github = github!(items, rules: rules, github: [statuses: statuses])
    preview = preview!()
    assert %{possible: false} = row_of(preview, "I3", "status")
    assert %{possible: true, needs: "status"} = row_of(preview, "I3", "assignee")
    accept!(preview, ["I1"])
    assert Upkeep.left_out("example/repo") == []

    leave_out!(preview!())
    assert Upkeep.left_out("example/repo") == []

    # GitHub has the status now, so the item gets both changes or none.
    set(github, statuses: statuses ++ [{"s-Stale", "Stale"}])
    preview = preview!()
    assert [%{key: "status", possible: true}, %{key: "assignee", needs: "status"}] = preview.rows
    accept!(preview)
    assert %{status: "Stale", assignees: []} = item(github, "I3")
  end

  test "Show again changes nothing while Koba works on the board" do
    github = github!([issue(1, labels: @server)])
    leave_out!(preview!())
    test = self()

    # The first request of the next preview waits.
    set(github,
      break: fn
        "BoardIssues", _, _ ->
          send(test, {:held, self()})

          receive do
            :go -> nil
          after
            4_000 -> nil
          end

        _, _, _ ->
          nil
      end
    )

    {:ok, _} = Tasks.start(Upkeep.task("example/repo"))
    assert_receive {:held, held}, 5_000
    assert {:error, "Koba works on this board now" <> _} = Upkeep.show_again("example/repo", "I1")
    assert [%{item_id: "I1"}] = Upkeep.left_out("example/repo")
    send(held, :go)
    assert settle!().rows == []

    set(github, break: fn _, _, _ -> nil end)
    assert :ok = Upkeep.show_again("example/repo", "I1")
    assert [%{key: "milestone"}] = preview!().rows
  end

  # A preview ended, but the server did not see the end of its process yet. So the next job is in the queue. When
  # the server then starts it, it is in the queue for the first look, and it is a run for the second one.
  test "a job that leaves the queue during the question is not lost" do
    github!([issue(1, labels: @server)])
    test = self()

    work = fn run, task ->
      send(test, {:began, self()})
      hold(:go)
      Upkeep.preview(run, task)
      send(test, {:closed, self()})
      hold(:end)
    end

    stop_supervised!(Koba.Tasks.Supervisor)
    start_supervised!({Koba.Tasks.Supervisor, work: work, tick?: false})
    task = Upkeep.task("example/repo")

    assert {:ok, :started} = Tasks.start(task)
    assert_receive {:began, first}, 5_000
    send(first, :go)
    assert_receive {:closed, ^first}, 20_000
    assert {:ok, :queued} = Tasks.start(task)

    # The first job ends after the question about the runs, and the second one starts.
    event = (Koba.Repo.config()[:telemetry_prefix] || [:koba, :repo]) ++ [:query]
    runs = Tasks.Run.__schema__(:source)

    start = fn _, _, metadata, _ ->
      if self() == test and metadata[:source] == runs do
        :telemetry.detach("upkeep-busy")
        send(first, :end)

        receive do
          {:began, second} -> send(test, {:second, second})
        after
          5_000 -> :ok
        end
      end
    end

    :telemetry.attach("upkeep-busy", event, start, nil)
    on_exit(fn -> :telemetry.detach("upkeep-busy") end)

    assert Upkeep.busy?("example/repo")
    :telemetry.detach("upkeep-busy")

    send(first, :end)

    second =
      receive do
        {:second, second} -> second
        {:began, second} -> second
      after
        5_000 -> flunk("The second job did not start")
      end

    assert Tasks.queue() == []
    assert Upkeep.busy?("example/repo")
    send(second, :go)
    assert_receive {:closed, ^second}, 20_000
    send(second, :end)
    assert %{state: "open"} = settle!()
  end

  defp hold(word) do
    receive do
      ^word -> :ok
    after
      30_000 -> :ok
    end
  end

  test "K44-AC4 a left out change comes back when the labels lead to another value" do
    github = github!([issue(1, labels: @server)])
    preview = preview!()
    assert :ok = Upkeep.leave_out(preview.id, "this computer")
    assert preview!().rows == []
    person(github, "I1", labels: ["component:tooling"])
    assert [%{after: ["Tooling"]}] = preview!().rows
  end

  test "K44-AC4 after Take back of another value than the proposed one, the row stays out" do
    github!([issue(1, labels: @server)])
    preview = preview!()
    values = %{hd(preview.rows).id => "Tooling"}
    assert :ok = Upkeep.accept(preview.id, values, "this computer")
    settle!()
    assert :ok = Upkeep.take_back(preview.id, "this computer")
    settle!()
    assert [%{after: ["Tooling"]}] = Upkeep.left_out("example/repo")
    assert preview!().rows == []
  end

  test "K44-AC5 two repositories with different files get different values" do
    items = [issue(1, labels: ["bug"])]

    values =
      for name <- ["Server v1", "Tooling"] do
        milestones = [%{"name" => name, "labels" => ["bug"]}]
        github = github!(items, rules: rules(%{"milestones" => milestones}))
        [row] = preview!().rows
        stop_supervised!(Agent)
        refute Process.alive?(github)
        row.after
      end

    assert values == [["Server v1"], ["Tooling"]]
  end

  test "K44-AC14 a bad file gives an error and no preview" do
    github!([issue(1)], rules: %{"schema_version" => 1, "milestone" => []})
    assert preview!() == nil
    {[run], 1} = Tasks.history("board:example/repo", 5)
    assert run.state == "failed"
    assert run.error =~ ".koba/board.json"
    assert run.error =~ "milestone"
  end

  test "a second click, and a click on an old preview, change nothing" do
    github = github!([issue(1, labels: @server)])
    old = preview!()
    new = preview!()
    values = %{hd(old.rows).id => "Server v1"}
    assert {:error, "The preview changed" <> _} = Upkeep.accept(old.id, values, "this computer")
    assert {:error, "Select one change" <> _} = Upkeep.accept(new.id, %{}, "this computer")
    # A row of another preview, and a value that the page did not offer.
    assert {:error, _} = Upkeep.accept(new.id, values, "this computer")

    assert {:error, text} =
             Upkeep.accept(new.id, %{hd(new.rows).id => "Invented"}, "this computer")

    assert text =~ "#1"
    assert Upkeep.current("example/repo").state == "open"
    assert changes(github) == []

    accept!(new)
    assert {:error, _} = Upkeep.accept(new.id, %{hd(new.rows).id => "Server v1"}, "this computer")
    assert length(changes(github)) == 1
  end

  test "a missing right for the board is an error that names it" do
    message = "Your token has not been granted the required scopes: ['read:project']"

    broken = fn operation, _, _ ->
      if operation == "BoardProject", do: {:error, "INSUFFICIENT_SCOPES", message}
    end

    github!([issue(1)], github: [break: broken])
    assert preview!() == nil
    {[run], 1} = Tasks.history("board:example/repo", 5)
    assert run.error =~ "read:project"
  end
end
