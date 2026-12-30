defmodule Koba.TabsSessionGoneTest do
  @moduledoc "The tabs of a run whose session Rex no longer has are closed (#35)."
  use Koba.DataCase, async: false

  import Koba.AgentFixture
  alias Koba.Work
  alias Koba.Work.{Attempts, RexScope, Tabs}

  setup do
    root = agents!()

    ticket = %{
      repository: "example/repo",
      number: 35,
      title: "Tabs",
      url: "https://example.test",
      work: [],
      parts: [],
      step: %{number: 3}
    }

    {:ok, run} = Work.start(ticket, %{"place" => "rex"})
    run = wait_for(run.id, & &1.session)
    wait_until(fn -> :sys.get_state(Work.Server).programs == %{} end)
    {:ok, run} = RexScope.pin(Work.update(run, mode: "steps", state: "failed"))
    {:ok, attempt} = Attempts.start(run, [], 2, "claude", state: "done", window: "w", block: "b")
    run = Work.update(run, RexScope.location(run, run.session, "w", run.block, attempt.id))

    # The saved location is not the one of now, so Koba must not close a tab there.
    scope = Map.put(run.rex_scope, "version", "an older version")
    run = Work.update(run, rex_scope: scope, finished_at: DateTime.utc_now(:second))
    File.write!(Path.join(root, "rex.log"), "")
    %{root: root, run: run}
  end

  test "a session that Rex still has keeps the message, and Koba closes nothing", c do
    assert {:error, "Koba could not close all tabs. It tries again later." <> _} =
             Tabs.close(c.run)

    run = Work.get(c.run.id)
    assert run.tabs_problem =~ "It tries again later."
    assert run.tabs_closed_at == nil
    assert run.session == c.run.session
    refute read(c.root, "rex.log") =~ "block close"
  end

  test "a session that Rex no longer has ends the message", c do
    assert {:error, _} = Tabs.close(c.run)
    File.write!(Path.join(c.root, "session-gone"), "")

    assert Tabs.close(c.run) == :ok

    run = Work.get(c.run.id)
    assert run.tabs_problem == nil
    assert run.tabs_closed_at != nil
    assert run.session == nil
    assert Enum.all?(Attempts.list(run), &(&1.block == nil))
    refute Tabs.open?(run)
    refute read(c.root, "rex.log") =~ ~r/block close|kill/
  end
end
