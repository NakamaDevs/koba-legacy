defmodule Koba.SandboxTest do
  use ExUnit.Case, async: true

  alias Koba.Sandbox
  alias Koba.Sandbox.Synthetic

  @control %{id: "control", patch: "original", engine: "synthetic"}
  @candidate %{id: "second", patch: "candidate", engine: "synthetic"}

  test "K72-AC1 independent trial resources and alternating control order" do
    spec = Sandbox.fixture()
    assert {:ok, plan} = Sandbox.plan(:solutions, spec, [@control, @candidate])
    assert Enum.map(plan.trials, & &1.candidate.id) == ~w(control second second control)

    for key <- [:id, :disk, :database, :port, :session, :identity] do
      assert Enum.uniq_by(plan.trials, &Map.fetch!(&1, key)) == plan.trials
    end

    assert {:error, _} = Sandbox.plan(:solutions, spec, [@candidate])

    assert {:error, _} =
             Sandbox.plan(:solutions, Map.delete(spec, :image), [@control, @candidate])

    assert {:error, _} =
             Sandbox.plan(:solutions, spec, [@control, %{@candidate | engine: "other"}])

    assert {:error, _} = Sandbox.plan(:engines, spec, [@control, @candidate])

    assert {:ok, _} =
             Sandbox.plan(:engines, spec, [
               @control,
               %{@candidate | engine: "other", patch: "original"}
             ])
  end

  test "K72-AC1 a different host or fixture prevents a comparison" do
    {:ok, plan} = Sandbox.plan(:solutions, Sandbox.fixture(), [@control, @candidate])
    result = Sandbox.run(plan, Synthetic)
    assert result.comparable
    assert result.winner == nil
    assert Enum.all?(result.rows, &(&1.status == :passed))
    [one | others] = result.rows
    changed = %{one | conditions: %{one.conditions | host: "different"}}
    assert %{comparable: false, winner: nil} = Sandbox.report(plan, [changed | others])
  end

  test "K72-AC2 a failure does not hide another trial, and a resume skips finished work" do
    {:ok, plan} = Sandbox.plan(:solutions, Sandbox.fixture(), [@control, @candidate])
    result = Sandbox.run(plan, Synthetic)
    first = hd(result.rows)
    resumed = Sandbox.run(plan, Synthetic, [first])
    assert first == hd(resumed.rows)
    assert length(resumed.rows) == 4
    assert Enum.all?(resumed.rows, &(&1.measurements.disk_bytes == nil))

    assert Enum.all?(
             resumed.rows,
             &(&1.measurements.cold_us >= 0 and &1.measurements.warm_us >= 0)
           )

    assert %{comparable: false} = Sandbox.report(plan, [first])
    assert %{comparable: false} = Sandbox.report(plan, [first, first])
    rejected = %{first | status: :failed}
    assert %{comparable: false} = Sandbox.report(plan, [rejected | tl(result.rows)])
    mismatch = %{first | id: "foreign"}
    assert {:error, _} = Sandbox.run(plan, Synthetic, [mismatch])
  end

  test "K72-AC2 a memory limit rejects each trial and preserves the report" do
    spec = %{Sandbox.fixture() | memory_bytes: 1}
    {:ok, plan} = Sandbox.plan(:solutions, spec, [@control, @candidate])
    result = Sandbox.run(plan, Synthetic)
    assert Enum.all?(result.rows, &(&1.status == :limit))
    refute result.comparable
  end

  test "K72-AC2 a failed candidate does not hide the control" do
    bad = %{@candidate | patch: "broken"}
    {:ok, plan} = Sandbox.plan(:solutions, Sandbox.fixture(), [@control, bad])
    result = Sandbox.run(plan, Synthetic)
    assert [%{passed: 2}, %{passed: 0}] = result.summaries
    assert result.reason == :failed_checks
    assert length(result.rows) == 4
  end

  test "K72-AC3 retain a unique patch or an unconfirmed transfer" do
    state = %{
      owned: true,
      active: false,
      unique: false,
      transferred: true,
      archived: true,
      selected: true,
      deleted: false,
      before_bytes: 400,
      after_bytes: 90
    }

    assert %{action: :keep} = Sandbox.retention(%{state | unique: true})
    assert %{action: :keep} = Sandbox.retention(%{state | transferred: false})
    assert %{action: :keep} = Sandbox.retention(%{state | active: true})
    assert %{action: :keep} = Sandbox.retention(%{state | owned: false})

    assert %{action: :review, retained: [:patch, :report], recovered_bytes: nil} =
             Sandbox.retention(state)

    assert %{action: :collected, recovered_bytes: 310} =
             Sandbox.retention(%{state | deleted: true})

    assert %{recovered_bytes: nil} = Sandbox.retention(%{state | deleted: true, after_bytes: nil})
  end
end
