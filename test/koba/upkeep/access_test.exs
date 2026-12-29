defmodule Koba.Upkeep.AccessTest do
  @moduledoc "Only the page changes a board. See `docs/specs/k44-keep-the-board-current.md`."
  use Koba.DataCase, async: false

  import Koba.BoardFixture

  alias Koba.{Tasks, Upkeep}

  @actions ~r/Upkeep\.(accept|accept_rules|rest|take_back)\(/

  test "K44-AC6 no address of the API, no tool of MCP, and no command changes a board" do
    routes = for route <- KobaWeb.Router.__routes__(), route.path =~ ~r"/board", do: route
    assert [%{path: "/boards/:owner/:name", verb: :get}] = routes

    tools = for tool <- AshAi.exposed_tools(otp_app: :koba), do: to_string(tool.name)
    assert "start" in tools
    refute Enum.any?(tools, &(&1 =~ ~r/board|upkeep|preview|accept|take_back/))
    refute File.read!("bin/koba") =~ ~r/board/i

    # The only caller in all of the code.
    callers = for file <- Path.wildcard("lib/**/*.ex"), File.read!(file) =~ @actions, do: file
    assert callers == ["lib/koba_web/live/board_live.ex"]
  end

  test "K44-AC6 a step by hand of the page of a task does not start a change" do
    server!()
    github = github!([issue(1, labels: ["component:server"])])
    preview = preview!()
    task = Upkeep.task("example/repo")

    for key <- ["run", "back"] do
      assert_raise FunctionClauseError, fn ->
        Tasks.start_step(task, %{id: preview.task_run_id}, key, [])
      end
    end

    assert changes(github) == []
  end

  test "K44-AC6 AGENTS.md forbids the buttons for an agent" do
    text = "AGENTS.md" |> File.read!() |> String.replace(~r/\s+/, " ")
    [rule] = Regex.run(~r/On the page of a board \(K44\)[^.]*\./, text)
    assert rule =~ "an agent must not press"

    for button <- ["Change … on GitHub", "Do the rest", "Take back", "Accept the rules"],
        do: assert(rule =~ button)

    assert rule =~ "without the yes of the owner"
  end
end
