defmodule Koba.ProfileTrialTest do
  use Koba.DataCase, async: false

  alias Koba.Work.ProfileTrial

  setup do
    start_supervised!(Koba.Jido)
    %{id: Ecto.UUID.generate()}
  end

  defp input(reason \\ :stopped, budget \\ 12),
    do: %{revision: "fixture-revision", operations: 4, budget: budget, interruption: reason}

  test "K75-AC1 compares the same work and accounts for replay", %{id: id} do
    for reason <- [:stopped, :quota] do
      assert {:ok, report} = ProfileTrial.run(id <> Atom.to_string(reason), input(reason))
      assert report["revision"] == "fixture-revision"
      assert report["budget"] == 12
      assert report["source"] == "synthetic"
      direct = report["direct"]
      checkpoint = report["checkpoint"]
      assert direct["interrupted_calls"] == 2
      assert checkpoint["interrupted_calls"] == 2
      assert direct["replay_calls"] == 4
      assert checkpoint["replay_calls"] == 2
      assert direct["status"] == "completed"
      assert checkpoint["status"] == "completed"
      assert direct["receipts"] == checkpoint["receipts"]
      assert length(direct["receipts"]) == 4
      assert Enum.uniq(direct["receipts"]) == direct["receipts"]
    end
  end

  test "K75-AC1 enforces the same total budget", %{id: id} do
    assert {:ok, report} = ProfileTrial.run(id, input(:stopped, 4))
    assert report["direct"]["status"] == "budget_exhausted"
    assert report["direct"]["interrupted_calls"] + report["direct"]["replay_calls"] == 4
    assert report["checkpoint"]["status"] == "completed"
  end

  test "K75-AC2 a hang is uncertain and is never replayed", %{id: id} do
    assert {:ok, report} = ProfileTrial.run(id, input(:hang))

    for path <- ~w(direct checkpoint) do
      assert report[path]["status"] == "uncertain"
      assert report[path]["interrupted_calls"] == 3
      assert report[path]["replay_calls"] == 0
      assert length(report[path]["receipts"]) == 2
    end
  end

  test "K75-AC3 Jido keeps the result and rejects changed inputs", %{id: id} do
    assert {:ok, result} = ProfileTrial.run(id, input())
    :ok = stop_supervised(Koba.Jido)
    start_supervised!(Koba.Jido)
    assert {:ok, ^result} = ProfileTrial.run(id, input())
    assert {:error, :identity_mismatch} = ProfileTrial.run(id, input(:quota))
  end

  test "K75-AC3 an unfinished claim is not replayed", %{id: id} do
    assert {:error, :unknown} = ProfileTrial.run(id, input(), fn _ -> raise "lost" end)
    assert {:error, :unknown} = ProfileTrial.run(id, input(), fn _ -> flunk("replayed") end)
  end

  test "K75-AC4 the real Pi adapter reports unsupported" do
    assert {:error, :unsupported} = ProfileTrial.pi_durable(input())
  end
end
