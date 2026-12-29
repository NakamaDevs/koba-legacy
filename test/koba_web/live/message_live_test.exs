defmodule KobaWeb.MessageLiveTest do
  @moduledoc """
  The words of the owner, a start that fails, and a worktree that is gone. See
  `docs/specs/k90-one-true-state.md`.
  """
  use KobaWeb.ConnCase, async: false

  import Koba.AgentFixture
  import Koba.ApiFixture, only: [issue: 1, issue: 2, observe!: 1, run!: 3]
  import Phoenix.LiveViewTest

  alias Koba.{GitFixture, Repo, Work}
  alias Koba.Work.{Attempts, Messages, Run, Server}

  @page "/tickets/example/repo/7"
  @words "Use CSV, and keep the header"
  @send "form[phx-submit=work-say]"

  setup %{conn: conn} do
    if not Application.get_env(:koba, :durable_steps), do: start_supervised!(Koba.Jido)
    root = agents!()
    observe!([issue(7)])
    on_exit(fn -> File.rm_rf(Path.join(root, "hold")) end)
    %{conn: %{conn | host: "localhost"}, root: root, clone: Path.join(root, "workspace/repo")}
  end

  # A run that stopped after its first step, with the tab of this step.
  defp stopped!(clone, fields \\ [], tries \\ [{2, "claude", "done", []}]) do
    good = %{"result" => "done", "summary" => "Good.", "decisions" => []}
    tries = for {step, kind, state, _} <- tries, do: {step, kind, state, [handoff: good]}
    base = [mode: "steps", place: "rex", session: "session:1", state: "failed", step: 2]
    base = base ++ [clone: clone, message: "It broke", finished_at: ~U[2026-12-26 11:00:00Z]]
    run!(7, Keyword.merge(base, fields), tries)
  end

  defp open(conn) do
    {:ok, view, _} = live(conn, @page)
    render_async(view)
    view
  end

  defp log(root) do
    case File.read(Path.join(root, "rex.log")) do
      {:ok, text} -> String.split(text, "\n", trim: true)
      _ -> []
    end
  end

  defp opened(root), do: Enum.filter(log(root), &(&1 =~ ~r/^(new|window new) /))
  defp closed(root), do: Enum.filter(log(root), &(&1 =~ ~r/^(block close|session)/))

  defp say(view, text), do: view |> element(@send) |> render_submit(%{"text" => text})

  defp field(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#{@send} textarea[name=text]")
    |> LazyHTML.text()
    |> String.trim()
  end

  # Another worktree has the branch of the ticket, so Git refuses the first one of the run.
  defp taken!(clone, branch) do
    folder = Path.join(Path.dirname(clone), "other")
    GitFixture.git!(clone, ["worktree", "add", "-q", "-b", branch, folder])
  end

  test "K55-AC7 a run without its worktree offers only \"Start again\"", %{
    conn: conn,
    root: root,
    clone: clone
  } do
    run = stopped!(clone)
    run |> Messages.save(@words) |> Messages.failed("Rex did not answer")
    view = open(conn)
    assert has_element?(view, "#worktree-gone", run.folder)
    assert has_element?(view, "#start-again")
    refute has_element?(view, "#agent-state", "Go on")
    for selector <- [@send, "#go-on", "#open-in-rex"], do: refute(has_element?(view, selector))
    assert Work.get(run.id).worktree == "gone"

    # Also a message from an old page opens nothing.
    assert {:error, "The worktree " <> _} = Work.say(run, "", "Go on")
    assert opened(root) == []

    # The form has the words that nobody got, and the new run gets its own worktree.
    view |> element("#start-again") |> render_click()
    assert has_element?(view, "#start-again-text", run.branch)

    assert view |> element("form[phx-submit=work-start] textarea[name='start[text]']") |> render() =~
             @words

    assert opened(root) == []

    File.write!(Path.join(root, "silent"), "")

    view
    |> element("form[phx-submit=work-start]")
    |> render_submit(%{"start" => %{"text" => @words}})

    [new, old] = Work.runs("example/repo", 7)
    assert old.id == run.id
    assert old.finished_at
    look_for(new.id, fn _ -> File.dir?(Path.join(clone, new.folder)) end)
    assert opened(root) != []
    assert Enum.any?(Messages.list(new), &(&1.text == @words))
  end

  test "K55-AC7 a folder that is there, and a clone that is not, are not \"gone\"", %{
    conn: conn,
    clone: clone
  } do
    run = stopped!(clone)
    worktree!(run)
    view = open(conn)
    refute has_element?(view, "#worktree-gone")
    assert has_element?(view, @send)

    Repo.update!(Ecto.Changeset.change(Work.get(run.id), clone: clone <> "-no-disk"))
    view = open(conn)
    refute has_element?(view, "#worktree-gone")
    assert Work.get(run.id).worktree == "unknown"
  end

  test "K55-AC8 K55-AC14 a start that fails leaves no tab, and the words stay", %{
    conn: conn,
    root: root,
    clone: clone
  } do
    {:ok, ticket} = Koba.Board.ticket("example/repo", 7)
    taken!(clone, "feat/GH-7-synthetic-7")
    # With one conversation, the session is only for this start. Rex says that its program ended.
    File.write!(Path.join(root, "ended"), "")
    {:ok, run} = Work.start(ticket, %{"place" => "rex", "text" => @words})
    run = look_for(run.id, &(&1.state == "failed" and &1.finished_at != nil))
    assert run.branch == "feat/GH-7-synthetic-7"
    assert closed(root) == ["block close -s session:1 block:1"]
    assert run.session == nil

    view = open(conn)
    assert has_element?(view, "#agent [role=alert]", "feat/GH-7-synthetic-7")
    refute has_element?(view, "#agent", "The agent has it")
    assert has_element?(view, "[data-words=failed]", @words)
    assert field(view) == @words
  end

  test "K55-AC8 the other tabs of the ticket stay after a start that failed", %{
    conn: conn,
    root: root,
    clone: clone
  } do
    run = stopped!(clone, [state: "waits", step: nil, message: nil, finished_at: nil], [])
    taken!(clone, run.branch)
    :ok = Server.launch(run)
    # Koba tries it and its correction 4 times, and then it asks. Each try had its own tab.
    look_for(run.id, &((&1.message || "") =~ "failed 4 times"))
    attempts = Attempts.list(run)
    assert Enum.all?(attempts, &(&1.block == nil))
    # The session with its other tab is still there.
    assert closed(root) ==
             for(tab <- 1..length(attempts), do: "block close -s session:1 block:t#{tab}")

    assert Work.get(run.id).session == "session:1"
    view = open(conn)
    assert has_element?(view, "#agent", "already")
    refute has_element?(view, "#agent", "The agent has it")
  end

  test "K55-AC14 a message that starts no agent is in the field, also after a reload", %{
    conn: conn,
    root: root,
    clone: clone
  } do
    worktree!(stopped!(clone, session: nil))
    # The false Rex says this. It is not a text of the real one.
    File.write!(Path.join(root, "refuse"), "")
    view = open(conn)
    say(view, @words)
    [run] = Work.runs("example/repo", 7)
    look_for(run.id, &(&1.message == "Error: no Rex server"))

    for view <- [view, open(conn)] do
      assert field(view) == @words
      assert has_element?(view, "#message-problem", "Error: no Rex server")
      assert has_element?(view, "[data-words=failed]", @words)
      refute has_element?(view, "#agent", "The agent has it")
    end
  end

  # #157: the words are now "Koba has it", then "The agent has it since", then "The agent answered at".
  test "K55-AC15 \"The agent has it\" shows only after the agent has the message", %{
    conn: conn,
    root: root
  } do
    {:ok, ticket} = Koba.Board.ticket("example/repo", 7)
    {:ok, run} = Work.start(ticket, %{"place" => "rex"})
    wait_for(run.id, & &1.session)
    look_for(run.id, &(&1.state == "waits"))
    view = open(conn)
    say(view, @words)
    assert has_element?(view, "#message-state", "Koba has it. The agent does not have it yet")
    refute has_element?(view, "#message-state", "The agent has it since")
    refute has_element?(view, "#message-state", "The agent answered")
    refute has_element?(view, "#agent", "Sent to the agent")
    assert Enum.any?(log(root), &(&1 =~ "send " and &1 =~ @words))

    # The hook of Claude Code writes that the agent took it.
    hook = Path.join([Work.home(), ".koba/runs", run.id, "event.pl"])
    event = ~s({"hook_event_name":"UserPromptSubmit","prompt":"#{@words}"})
    input = Path.join(root, "event.json")
    File.write!(input, event)
    assert {_, 0} = Koba.Command.run(["perl", hook], input: input)
    look_for(run.id, fn run -> match?([%{state: "got"}], Messages.list(run)) end)
    assert has_element?(view, "#message-state", "The agent has it since")
    assert has_element?(view, "[data-words=got]", @words)
    assert field(view) == ""
  end

  test "K55-AC15 a session that did not begin does not have the message", %{
    conn: conn,
    root: root,
    clone: clone
  } do
    worktree!(stopped!(clone))
    # The tab opens, and Claude Code says nothing.
    File.write!(Path.join(root, "silent"), "")
    view = open(conn)
    say(view, @words)
    [run] = Work.runs("example/repo", 7)
    run = wait_for(run.id, &(&1.block != nil and &1.finished_at == nil))
    assert has_element?(view, "#message-state", "Koba has it. The agent does not have it yet")
    refute has_element?(view, "#message-state", "The agent has it since")
    assert %Run{state: "starting"} = run
    :ok = Work.stop(run)
    assert field(view) == @words
  end

  test "K55-AC14 the history of a closed ticket has the words", %{conn: conn, clone: clone} do
    run = stopped!(clone)
    Messages.save(run, @words)
    observe!([issue(8)])
    Koba.ApiFixture.close!(7)
    view = open(conn)
    assert has_element?(view, "#agent-history [data-words]", @words)
    refute has_element?(view, @send)
  end
end
