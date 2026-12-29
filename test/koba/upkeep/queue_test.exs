defmodule Koba.Upkeep.QueueTest do
  @moduledoc "A job of a board in the queue. See `docs/specs/k44-keep-the-board-current.md`, decision 52."
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Koba.{Database, Repo}
  alias Koba.Tasks.Server

  test "K44 without the database, a waiting job stays in the queue and the server stays up" do
    # Only for this process: a database that does not answer.
    Repo.put_dynamic_repo(:no_database)
    task = %{"id" => "board:example/repo", "repository" => "example/repo"}
    state = %{active: %{}, queue: [%{number: 1, run_id: 7, task: task}]}

    capture_log(fn ->
      assert {:reply, {:error, text}, ^state} = Server.handle_call({:remove, 1}, nil, state)
      assert text == Database.text()
    end)
  end
end
