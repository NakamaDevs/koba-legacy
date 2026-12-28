defmodule Koba.AttemptsTest do
  use Koba.DataCase, async: true

  alias Koba.Repo
  alias Koba.Work.{Attempts, Run}

  setup do
    now = DateTime.utc_now(:second)
    id = Ecto.UUID.generate()

    # As a row from before the update, without a mode.
    Repo.insert_all("work_runs", [
      %{
        id: Ecto.UUID.dump!(id),
        repository: "example/repo",
        number: "7",
        title: "Synthetic",
        place: "headless",
        clone: "repo",
        folder: ".worktrees/GH-7",
        branch: "feat/GH-7",
        state: "working",
        started_at: now,
        changed_at: now
      }
    ])

    %{run: Repo.get(Run, id)}
  end

  test "K23-AC2 two processes with the same news start one attempt", %{run: run} do
    assert {:ok, first} = Attempts.start(run, [], 7, "claude")
    assert Attempts.start(run, [], 7, "claude") == {:error, :exists}
    assert Attempts.start(run, [], 8, "program") == {:error, :exists}

    assert {:ok, second} = Attempts.start(run, [first], 7, "claude")
    assert {second.attempt, second.position} == {2, 2}
    assert Enum.map(Attempts.list(run), & &1.id) == [first.id, second.id]
  end

  test "K23-AC22 only the newest attempts that are not old count", %{run: run} do
    for step <- [6, 7, 8, 9],
        do: {:ok, _} = Attempts.start(run, Attempts.list(run), step, "claude")

    :ok = Attempts.go_back(run, 7)
    assert run |> Attempts.list() |> Attempts.valid() |> Map.keys() == [6]

    {:ok, again} = Attempts.start(run, Attempts.list(run), 7, "claude")
    valid = run |> Attempts.list() |> Attempts.valid()
    assert Map.keys(valid) == [6, 7]
    assert valid[7].id == again.id and again.attempt == 2
  end

  test "K38-AC2 K38-AC3 the newest try with a saved tab, for the run or for a step", %{run: run} do
    assert Attempts.tab([]) == nil

    for {step, kind, tab} <- [
          {9, "program", 1},
          {9, "fix", 2},
          {10, "claude", 3},
          {10, "claude", 4},
          {12, "program", nil}
        ] do
      fields = if tab, do: [window: "w#{tab}", block: "block:t#{tab}"], else: []
      {:ok, _} = Attempts.start(run, Attempts.list(run), step, kind, fields)
    end

    tries = run |> Attempts.list() |> Enum.reverse()
    assert Attempts.tab(tries).window == "w4"
    assert Attempts.tab(tries, 9).window == "w2"
    assert Attempts.tab(tries, 10).window == "w4"
    assert Attempts.tab(tries, 12) == nil
    assert Attempts.tab(tries, 7) == nil

    # The tab of an old try is still the newest tab of its step.
    :ok = Attempts.go_back(run, 10)
    assert run |> Attempts.list() |> Attempts.tab(10) |> Map.get(:window) == "w4"
  end
end
