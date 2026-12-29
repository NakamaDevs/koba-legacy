defmodule Koba.SandboxTrialsTest do
  use Koba.DataCase, async: false

  alias Koba.Sandbox.Trials

  setup do
    start_supervised!(Koba.Jido)
    %{scope: %{workspace: "test", experiment: Ecto.UUID.generate()}}
  end

  defp config, do: %{qemu_sha256: "qemu", qemu_img_sha256: "img", assets: %{disk: "same"}}
  defp trial(id \\ "control"), do: %{id: id, candidate: "original", seed: 100}

  defp result(status),
    do: %{
      status: status,
      actual: if(status == :passed, do: 5050, else: 5051),
      expected: 5050,
      cleanup: :confirmed
    }

  test "records distinct results and reuses them after Jido restarts", %{scope: scope} do
    owner = self()

    executor = fn _, t ->
      send(owner, {:started, t.id})
      {:ok, result(if(t.id == "control", do: :passed, else: :failed))}
    end

    assert {:ok, good} = Trials.run(scope, trial(), config(), executor)
    assert {:ok, bad} = Trials.run(scope, trial("candidate"), config(), executor)
    assert good["status"] == "passed" and bad["status"] == "failed"
    assert good["actual"] == 5050 and bad["actual"] == 5051
    assert good["cleanup"] == "confirmed" and bad["cleanup"] == "confirmed"
    assert_receive {:started, "control"}
    assert_receive {:started, "candidate"}
    :ok = stop_supervised(Koba.Jido)
    start_supervised!(Koba.Jido)
    assert {:ok, ^good} = Trials.run(scope, trial(), config(), fn _, _ -> flunk("duplicate") end)

    assert {:ok, ^bad} =
             Trials.run(scope, trial("candidate"), config(), fn _, _ -> flunk("duplicate") end)

    assert {:ok, [_, _]} = Trials.history(scope, "control")
  end

  test "a competing request and a lost result never launch twice", %{scope: scope} do
    owner = self()

    task =
      Task.async(fn ->
        Trials.run(scope, trial(), config(), fn _, _ ->
          send(owner, {:started, self()})

          receive do
            :finish -> {:ok, result(:passed)}
          end
        end)
      end)

    assert_receive {:started, worker}

    assert {:error, :unknown} =
             Trials.run(scope, trial(), config(), fn _, _ -> flunk("duplicate") end)

    Task.shutdown(task, :brutal_kill)
    send(worker, :finish)

    assert {:error, :unknown} =
             Trials.run(scope, trial(), config(), fn _, _ -> flunk("duplicate") end)

    assert {:ok, [_]} = Trials.history(scope, "control")
  end

  test "an inconsistent guest claim cannot become a pass", %{scope: scope} do
    assert {:ok, %{"status" => "unknown"}} =
             Trials.run(scope, trial(), config(), fn _, _ ->
               {:ok, %{status: :passed, actual: 5051, expected: 5050, cleanup: :confirmed}}
             end)
  end

  test "fixture results cannot be reused as real process evidence", %{scope: scope} do
    assert {:ok, %{"source" => "synthetic_fixture"}} =
             Trials.run(scope, trial(), config(), fn _, _ -> {:ok, result(:passed)} end)

    assert {:error, :identity_mismatch} = Trials.run(scope, trial(), config())
  end

  test "a changed input cannot reuse the same trial ID", %{scope: scope} do
    assert {:ok, _} = Trials.run(scope, trial(), config(), fn _, _ -> {:ok, result(:passed)} end)

    assert {:error, :identity_mismatch} =
             Trials.run(scope, %{trial() | seed: 101}, config(), fn _, _ -> flunk("duplicate") end)

    assert {:error, :identity_mismatch} =
             Trials.run(scope, trial(), Map.put(config(), :qemu_sha256, "other"), fn _, _ ->
               flunk("duplicate")
             end)
  end
end
