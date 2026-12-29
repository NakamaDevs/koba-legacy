defmodule Koba.Upkeep.NoticesTest do
  @moduledoc "What Koba keeps in the list of notifications about a board. See `docs/specs/k44-keep-the-board-current.md`."
  use Koba.DataCase, async: false

  import Koba.BoardFixture

  alias Koba.{Notices, Repo, Upkeep}
  alias Koba.Notices.Notice
  alias Koba.Tasks.{Server, Watch}

  @daily %{"schedule" => %{"every" => "day", "at" => "09:00"}}

  defp tick(days) do
    send(Server, {:tick, DateTime.add(DateTime.utc_now(:second), days, :day)})
    _ = :sys.get_state(Server)
    settle!()
  end

  # As `Koba.Tasks.Watcher` does after each run.
  defp look, do: DateTime.utc_now() |> Watch.look() |> Notices.warnings()

  test "K44-AC16 a preview of the schedule gives one notification, with the address of the board" do
    server!()
    github = github!([issue(1, labels: ["component:server"])], board: @daily)
    tick(0)
    tick(2)
    look()

    assert [%{kind: "warning", title: "Board of example/repo", path: path, count: 1}] =
             Repo.all(Notice)

    assert path == "/boards/example/repo"

    # The page exists.
    assert %{phoenix_live_view: {KobaWeb.BoardLive, _, _, _}} =
             Phoenix.Router.route_info(KobaWeb.Router, "GET", path, "localhost")

    assert changes(github) == []
  end

  test "K44-AC16 an empty preview, a run, and a take back give no notification" do
    server!()
    github = github!([issue(1, milestone: "Server v1")], board: @daily)
    tick(0)
    assert %{state: "empty"} = tick(2)
    look()
    assert Repo.all(Notice) == []

    person(github, "I1", milestone: nil, labels: ["component:server"])
    preview = accept!(preview!())
    assert preview.state == "done"
    assert :ok = Upkeep.take_back(preview.id, "this computer")
    assert settle!().back == "done"
    look()
    assert Repo.all(Notice) == []
  end
end
