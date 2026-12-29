defmodule Koba.Upkeep.RunTest do
  @moduledoc "The change of GitHub after the yes of the owner. See `docs/specs/k44-keep-the-board-current.md`."
  use Koba.DataCase, async: false

  import Koba.BoardFixture

  alias Koba.{Tasks, Upkeep}
  alias Koba.Upkeep.{Preview, Row, Source, Writer}

  @server ["component:server"]
  @all %{
    "status" => %{"missing" => "Todo"},
    "stale" => %{"from" => ["In Progress"], "days" => 7, "to" => "Stale"},
    "assignee" => %{"remove_in" => ["Stale", "Blocked"]}
  }

  setup do
    server!()
    :ok
  end

  defp three, do: for(n <- 1..3, do: issue(n, labels: @server))
  defp milestones(github), do: for(n <- 1..3, do: item(github, "I#{n}").milestone)
  defp states(preview), do: Enum.map(preview.rows, & &1.state)

  test "K44-AC2 exactly the accepted rows change, with the values of the page" do
    github = github!(three())
    preview = preview!()
    [one, two, _] = preview.rows

    assert :ok =
             Upkeep.accept(
               preview.id,
               %{one.id => "Server v1", two.id => "Tooling"},
               "this computer"
             )

    done = settle!()
    assert milestones(github) == ["Server v1", "Tooling", nil]
    assert length(changes(github)) == 2
    assert {done.state, states(done)} == {"done", ["changed", "changed", "left_out"]}
    assert [%{"what" => "Change", "from" => "this computer", "at" => _}] = done.clicks
  end

  test "a pull request, a label, a status, and an assignee change, also three fields of one item" do
    items = [
      pull(1, labels: @server, status: nil),
      issue(2,
        status: "In Progress",
        milestone: "Tooling",
        labels: ["bug"],
        assignees: ["ann", "bob"]
      )
    ]

    github = github!(items, rules: rules(Map.put(@all, "labels", [%{"one_of" => ["bug"]}])))
    preview = preview!()
    assert length(preview.rows) == 5
    done = accept!(preview)
    assert Enum.uniq(states(done)) == ["changed"]
    assert %{milestone: "Server v1", status: "Todo", labels: labels} = item(github, "P1")
    assert Enum.sort(labels) == ["bug", "component:server"]
    assert %{status: "Stale", assignees: []} = item(github, "I2")
  end

  for {field, changes, text} <- [
        {"title", [title: "New title"], "New title"},
        {"text", [body: "New text"], "the text"},
        {"label", [labels: ["component:server", "bug"]], "bug"},
        {"milestone", [milestone: "Tooling"], "Tooling"},
        {"assignee", [assignees: ["ann"]], "ann"},
        {"status", [status: "Blocked"], "Blocked"},
        {"state", [state: "CLOSED"], "closed"}
      ] do
    test "K44-AC3 a person changed the #{field} after the preview, so Koba does not change the item" do
      github = github!(three())
      preview = preview!()
      person(github, "I1", unquote(changes))
      before = item(github, "I1")
      done = accept!(preview)
      assert item(github, "I1") == before
      assert ["skipped", "changed", "changed"] = states(done)
      assert row_of(done, "I1", "milestone").note =~ unquote(text)
      assert done.state == "done"
    end
  end

  test "K44-AC3 a new comment stops only a change to stale" do
    items = [
      issue(1, status: "In Progress", milestone: "Tooling", assignees: ["ann"]),
      issue(2, labels: @server)
    ]

    github = github!(items, rules: rules(@all))
    preview = preview!()
    for id <- ["I1", "I2"], do: person(github, id, commented_at: "2026-12-20T10:00:00Z")
    done = accept!(preview)
    assert states(done) == ["skipped", "skipped", "changed"]
    assert row_of(done, "I1", "status").note =~ "comment"
    assert item(github, "I1").assignees == ["ann"]
  end

  # Item 1 has a row for its milestone, its status, and its label. Item 2 for its status and its assignees.
  defp complete! do
    items = [
      issue(1, labels: @server, status: nil),
      issue(2,
        status: "In Progress",
        milestone: "Tooling",
        labels: ["bug"],
        assignees: ["ann", "bob"]
      )
    ]

    github = github!(items, rules: rules(Map.put(@all, "labels", [%{"one_of" => ["bug"]}])))
    {github, preview!() |> accept!()}
  end

  test "K44-AC7 take back gives each field its value of before, and the field of a person stays" do
    {github, done} = complete!()
    person(github, "I1", milestone: "Tooling")
    assert :ok = Upkeep.take_back(done.id, "this computer")
    back = settle!()

    assert %{status: nil, labels: ["component:server"], milestone: "Tooling"} = item(github, "I1")
    assert %{status: "In Progress", assignees: assignees} = item(github, "I2")
    assert Enum.sort(assignees) == ["ann", "bob"]
    assert %{back: "stays", back_note: note} = row_of(back, "I1", "milestone")
    assert note =~ "Tooling"
    assert Enum.frequencies_by(back.rows, & &1.back) == %{"back" => 4, "stays" => 1}

    # The same changes do not come back at once, and there is nothing more to take back.
    count = length(changes(github))
    assert {:error, "There is nothing to take back."} = Upkeep.take_back(done.id, "this computer")
    assert preview!().rows == []
    assert length(changes(github)) == count
  end

  test "K44-AC7 take back goes on after a stop" do
    {github, done} = complete!()
    before = length(changes(github))

    set(github,
      break: fn
        "mutation " <> _, _, n when n == before + 2 -> :lost
        _, _, _ -> nil
      end
    )

    assert :ok = Upkeep.take_back(done.id, "this computer")
    assert %{back: "stopped", error: "" <> _} = settle!()
    set(github, break: fn _, _, _ -> nil end)
    assert :ok = Upkeep.take_back(done.id, "this computer")
    assert Enum.all?(settle!().rows, &(&1.back == "back"))
    # The second one was done, and its answer was lost, so Koba did not do it again.
    assert length(changes(github)) == before + 5
    assert %{status: nil, labels: ["component:server"], milestone: nil} = item(github, "I1")
  end

  for {name, answer, before_rest, rest} <- [
        {"no answer", :down, ["Server v1", nil, nil], ["I2", "I3"]},
        {"a lost answer", :lost, ["Server v1", "Server v1", nil], ["I3"]},
        {"the limit", {:http, 429}, ["Server v1", nil, nil], ["I2", "I3"]}
      ] do
    test "K44-AC8 the run stops at the second item, and then does the rest: #{name}" do
      github = github!(three())
      preview = preview!()
      answer = unquote(Macro.escape(answer))

      set(github,
        break: fn
          "mutation " <> _, _, 2 -> answer
          _, _, _ -> nil
        end
      )

      stopped = accept!(preview)
      assert {stopped.state, states(stopped)} == {"stopped", ["changed", "working", "accepted"]}
      assert stopped.error
      assert row_of(stopped, "I2", "milestone").note
      assert milestones(github) == unquote(before_rest)
      {[%{state: "failed", error: "" <> _} | _], _} = Tasks.history("board:example/repo", 5)

      forget(github)
      set(github, break: fn _, _, _ -> nil end)
      assert :ok = Upkeep.rest(stopped.id, "this computer")
      done = settle!()
      assert {done.state, done.error, Enum.uniq(states(done))} == {"done", nil, ["changed"]}
      assert milestones(github) == List.duplicate("Server v1", 3)
      ids = for {_, variables} <- changes(github), do: variables["id"]
      assert ids == unquote(rest)
      assert {:error, _} = Upkeep.rest(done.id, "this computer")
    end
  end

  test "K44-AC8 Koba started again in the middle of a run" do
    github = github!(three())
    preview = preview!()
    done = accept!(preview)
    # As a stop of the computer leaves it: the second change is done, and nobody wrote that.
    person(github, "I3", milestone: nil)
    [_, two, three] = done.rows
    Repo.update_all(from(r in Row, where: r.id == ^two.id), set: [state: "working"])
    Repo.update_all(from(r in Row, where: r.id == ^three.id), set: [state: "accepted"])
    Repo.update_all(Preview, set: [state: "running"])
    Tasks.interrupt_open_runs()

    assert %{state: "interrupted", error: "Koba started again" <> _} =
             Upkeep.current("example/repo")

    forget(github)
    assert :ok = Upkeep.rest(done.id, "this computer")
    assert Enum.uniq(states(settle!())) == ["changed"]
    assert [{"updateIssue", %{"id" => "I3"}}] = changes(github)
  end

  test "the ID of a status is a new one after the preview" do
    github = github!([issue(1, status: nil, milestone: "Tooling")], rules: rules(@all))
    preview = preview!()
    set(github, statuses: [{"new-1", "Todo"}, {"new-2", "Stale"}, {"new-3", "Blocked"}])
    accept!(preview, ["I1"])
    assert item(github, "I1").status == "Todo"
    assert [{_, %{"value" => "new-1"}} | _] = changes(github)
  end

  test "one refused item does not stop the others" do
    github = github!(three())
    preview = preview!()

    set(github,
      break: fn
        "mutation " <> _, _, 1 -> {:error, "NOT_FOUND", "It is gone"}
        _, _, _ -> nil
      end
    )

    done = accept!(preview)
    assert {done.state, states(done)} == {"done", ["failed", "changed", "changed"]}
    assert row_of(done, "I1", "milestone").note =~ "It is gone"
  end

  # The read number `number` of an item gets this answer.
  defp break_read(github, number, answer) do
    {:ok, reads} = Agent.start_link(fn -> 0 end)

    set(github,
      break: fn
        "BoardItem", _, _ ->
          if Agent.get_and_update(reads, &{&1 + 1, &1 + 1}) == number, do: answer

        _, _, _ ->
          nil
      end
    )
  end

  for {name, answer} <- [
        {"refuses the read", {:error, "NOT_FOUND", "Not now"}},
        {"still gives the old value", :old}
      ] do
    test "K44-AC8 GitHub #{name} after a good change, so Koba does not know the result" do
      github = github!(three())
      preview = preview!()

      answer =
        case unquote(Macro.escape(answer)) do
          :old -> %{node: shape(item(github, "I1"))}
          answer -> answer
        end

      # The first read is before the change, and the second one is after it.
      break_read(github, 2, answer)
      run = accept!(preview)
      assert {run.state, states(run)} == {"done", ["working", "changed", "changed"]}
      assert row_of(run, "I1", "milestone").note
      assert milestones(github) == List.duplicate("Server v1", 3)
      assert Upkeep.back?(run)

      # Koba finds its own change, and does not say that a person did it.
      forget(github)
      assert :ok = Upkeep.rest(run.id, "this computer")
      assert states(settle!()) == ["changed", "changed", "changed"]
      assert changes(github) == []
    end
  end

  test "K44-AC8 a refused read before the change does not forget that GitHub can have the value" do
    github = github!(three())
    preview = preview!()
    break_read(github, 2, {:error, "NOT_FOUND", "Not now"})
    run = accept!(preview)
    break_read(github, 1, {:error, "NOT_FOUND", "Not now"})
    assert :ok = Upkeep.rest(run.id, "this computer")
    assert states(settle!()) == ["working", "changed", "changed"]
    set(github, break: fn _, _, _ -> nil end)
    assert :ok = Upkeep.rest(run.id, "this computer")
    assert states(settle!()) == ["changed", "changed", "changed"]
  end

  test "K44-AC7 take back finds a value that it gave back before a refused read" do
    github = github!([issue(1, labels: @server)])
    preview = preview!()
    break_read(github, 2, {:error, "NOT_FOUND", "Not now"})
    run = accept!(preview)
    assert states(run) == ["working"]

    # The value is back after the change, but Koba cannot read it. Then the first read of the next try fails too.
    for number <- [2, 1] do
      break_read(github, number, {:error, "NOT_FOUND", "Not now"})
      assert :ok = Upkeep.take_back(run.id, "this computer")
      assert [%{back: "working"}] = settle!().rows
    end

    assert item(github, "I1").milestone == nil
    set(github, break: fn _, _, _ -> nil end)
    assert :ok = Upkeep.take_back(run.id, "this computer")
    assert [%{back: "back"}] = settle!().rows
    assert length(changes(github)) == 2
  end

  test "K44-AC11 Koba refuses a value that means the end of an item" do
    github =
      github!([issue(1, status: nil, milestone: "Tooling")],
        rules: rules(@all),
        entry: %{"statuses" => %{"Shipped" => "Done"}}
      )

    preview = preview!()
    row = row_of(preview, "I1", "status")
    refute "Done" in Upkeep.values(preview, row)

    for name <- ["Done", "Shipped"] do
      assert {:error, text} = Upkeep.accept(preview.id, %{row.id => name}, "this computer")
      assert text =~ "never sets it"
    end

    {:ok, names} = Source.names("example/repo", preview.rules)
    assert {:refused, _} = Writer.set(row.item, "status", [], ["Done"], names, %{})
    assert changes(github) == []
  end

  test "K44-AC11 the code has no way to close, delete, or make something" do
    files = [
      "lib/koba/upkeep.ex",
      "lib/koba_web/live/board_live.ex" | Path.wildcard("lib/koba/upkeep/*.ex")
    ]

    assert length(files) > 10
    writers = for file <- files, File.read!(file) =~ ~r/mutation\s*[({]/, do: Path.basename(file)

    # `fill.ex` adds a type or an assignee that is missing, and it takes back exactly what it added (#49).
    assert writers == ["fill.ex", "writer.ex"]

    fill = File.read!("lib/koba/upkeep/fill.ex")

    assert ~r/\{ (\w+)\(input/
           |> Regex.scan(fill)
           |> Enum.map(&List.last/1)
           |> Enum.uniq()
           |> Enum.sort() ==
             ~w(addAssigneesToAssignable removeAssigneesFromAssignable updateIssue)

    # `updateIssue` can also close, so a mutation of this file sets only the type.
    for [mutation] <- Regex.scan(~r/"mutation\(.*"/, fill),
        do: refute(mutation =~ ~r/state(Reason)?:|title:|body:/, mutation)

    names =
      ~r/\{ (\w+)\(input/
      |> Regex.scan(File.read!("lib/koba/upkeep/writer.ex"))
      |> Enum.map(&List.last/1)

    assert Enum.sort(names) ==
             ~w(addAssigneesToAssignable addLabelsToLabelable clearProjectV2ItemFieldValue
                removeAssigneesFromAssignable removeLabelsFromLabelable updateIssue updateProjectV2ItemFieldValue
                updatePullRequest)

    # `updateIssue` can also close, so its other fields are not there.
    refute File.read!("lib/koba/upkeep/writer.ex") =~ ~r/state(Reason)?:|title:|body:/
  end
end
