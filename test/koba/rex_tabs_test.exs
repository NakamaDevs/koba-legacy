defmodule Koba.RexTabsTest do
  @moduledoc "The commands for the tab of a step. See `docs/specs/k38-open-the-tab-of-a-step.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture

  alias Koba.Work.Rex

  @run %{session: "session:1", server: nil}
  @clients "client ls --json"
  @focus "block focus -s session:1 block:t2"
  @select "-C here do session.select session_id=session:1"
  @front "open -b com.superlogical.rex"

  setup do
    root = agents!()
    app!(root)
    %{root: root}
  end

  defp log(root), do: root |> read("rex.log") |> String.split("\n", trim: true)
  defp file!(root, name, text), do: File.write!(Path.join(root, name), text)

  test "K38-AC6 the pane, then the session, and then the app", %{root: root} do
    assert Rex.show(@run, "block:t2") == :ok
    assert log(root) == [@clients, @focus, @select, @front]
  end

  test "K38-AC6 an app on another computer does not come to the front here", %{root: root} do
    app!(root, "tailscale")
    assert Rex.show(@run, "block:t2") == :ok
    assert log(root) == [@clients, @focus, @select]
  end

  test "K38-AC6 without a connected app, nothing changes in Rex", %{root: root} do
    file!(root, "clients.json", ~s({"clients": []}))
    assert {:error, "Open the Rex app first" <> _} = Rex.show(@run, "block:t2")
    assert log(root) == [@clients]
  end

  test "K38-AC7 a closed tab still shows the session", %{root: root} do
    file!(root, "focus.error", ~s(Error: block target "block:t2" not found))
    assert Rex.show(@run, "block:t2") == :closed
    assert log(root) == [@clients, @focus, @select, @front]
  end

  test "K38-AC8 a closed session, and each other error, select nothing", %{root: root} do
    for {text, message} <- [
          {~s(Error: session target "session:1" not found),
           "The Rex session of this ticket is closed."},
          # The real text of Rex 1.1.0 for a pane of a closed session.
          {~s(Error: block target "block:t2" not found: session scope: session "session:1" not found),
           "The Rex session of this ticket is closed."},
          {"Error: the server does not answer", "Error: the server does not answer"},
          {"", "Rex does not answer"}
        ] do
      file!(root, "rex.log", "")
      file!(root, "focus.error", text)
      assert Rex.show(@run, "block:t2") == {:error, message}
      assert log(root) == [@clients, @focus]
    end
  end

  test "K38-AC8 a session that closes between the two commands", %{root: root} do
    for text <- [
          ~s(Error: session target "session:1" not found),
          # The real text of the Rex app 1.0.3.
          "Error: The operation couldn’t be completed. ((extension in RexMacOS):RexShared.Workspace." <>
            "(unknown context at $101e7b608).SessionNotFoundOnServerError error 1.)"
        ] do
      file!(root, "rex.log", "")
      file!(root, "select.error", text)

      assert Rex.show(@run, "block:t2") ==
               {:error, "The Rex session of this ticket is closed."}

      assert log(root) == [@clients, @focus, @select]
    end
  end

  test "K38-AC11 each command goes to the Rex server of the run", %{root: root} do
    app!(root, "tailscale")
    windows!(root, ["w2"])
    run = %{@run | server: "mini"}
    assert Rex.show(run, "block:t2") == :ok
    assert Rex.open_tabs(run) == {:ok, ["w2"]}

    assert log(root) ==
             Enum.map(
               [@clients, @focus, @select, "window ls -s session:1 --json"],
               &("-S mini " <> &1)
             )
  end

  test "K38-AC12 no answer about the open tabs is not an empty list", %{root: root} do
    assert Rex.open_tabs(@run) == :unknown
    file!(root, "windows.json", ~s({"windows": null}))
    assert Rex.open_tabs(@run) == :unknown
    windows!(root, [])
    assert Rex.open_tabs(@run) == {:ok, []}
  end
end
