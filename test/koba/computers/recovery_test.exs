defmodule Koba.Computers.RecoveryTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO

  alias Koba.Computers.{Computer, Recovery, State}

  @now ~U[2026-12-29 10:00:00Z]
  @node %Computer{id: "one", state: nil}
  @policy %{service: true, runner: true}

  defp check(value), do: {"one", @now, value}

  defp evidence(target) do
    %{
      route: check(:reachable),
      health: check({:failed, target}),
      supervisor: check({:failed, target}),
      runs: check(:idle)
    }
  end

  defp simulate(checks, policy \\ @policy, fixture \\ :success) do
    Recovery.simulate(@node, [], @now, checks, policy, fixture)
  end

  test "K78-AC1 the summary works without clones and distinguishes missing and old reports" do
    node = %{@node | state: %State{read_at: @now, rex: "works"}}

    assert %{status: :missing_telemetry, next_step: step, action: :none} =
             Recovery.summary(@node, ["one"], @now)

    assert step =~ "inventory"
    assert %{status: :missing_telemetry} = Recovery.summary(node, [], @now)
    assert %{status: :current} = Recovery.summary(node, ["one"], @now)
    assert %{status: :stale_telemetry} = Recovery.summary(node, ["one"], DateTime.add(@now, 600))
    assert %{status: :missing_telemetry} = Recovery.summary(node, ["one"], DateTime.add(@now, -1))

    assert %{status: :rex_unavailable, attempts: 0} =
             Recovery.summary(%{node | state: %{node.state | rex: "off"}}, ["one"], @now)
  end

  test "K78-AC2 a missing route or a failed route cannot authorize a restart" do
    checks = evidence(:service)

    assert %{status: :route_unreachable, attempts: 0} =
             simulate(%{checks | route: check(:unreachable)})

    assert %{attempts: 0} = simulate(Map.delete(checks, :route))

    for reading <- [
          nil,
          check({:failed, :runner}),
          {"two", @now, {:failed, :service}},
          {"one", DateTime.add(@now, -60), {:failed, :service}},
          {"one", DateTime.add(@now, 1), {:failed, :service}}
        ] do
      assert %{attempts: 0} = simulate(%{checks | supervisor: reading})
    end
  end

  test "K78-AC2 two power checks must agree and a live route contradicts power loss" do
    power = %{power: check(:off), console: check(:off)}
    assert %{status: :powered_off} = Recovery.summary(@node, [], @now, power)
    assert %{status: :conflicting_evidence} = Recovery.summary(@node, ["one"], @now, power)
    assert %{status: :conflicting_evidence} = simulate(Map.merge(evidence(:service), power))
    assert %{status: :conflicting_evidence} = simulate(%{power | console: check(:on)})
    assert %{status: :power_unconfirmed, attempts: 0} = simulate(Map.delete(power, :console))
  end

  test "K78-AC3 an active or unknown run blocks all attempts" do
    for target <- [:service, :runner] do
      checks = evidence(target)
      assert %{result: :active_run, attempts: 0} = simulate(%{checks | runs: check(:active)})
      assert %{result: :unknown_runs, attempts: 0} = simulate(Map.delete(checks, :runs))
      assert %{result: :policy_denied, attempts: 0} = simulate(checks, %{power: true})
      assert %{result: :policy_denied, attempts: 0} = simulate(checks, %{target => "true"})
      assert %{result: :policy_denied, attempts: 0} = simulate(checks, nil)
    end
  end

  test "K78-AC3 power needs a separate policy and only permits manual review" do
    checks = %{power: check(:off), console: check(:off), runs: check(:idle)}
    assert %{result: :policy_denied, attempts: 0} = simulate(checks)

    assert %{result: :manual_review, action: :none, attempts: 0} =
             simulate(checks, %{power: true})

    assert %{result: :active_run} = simulate(%{checks | runs: check(:active)}, %{power: true})
  end

  test "K78-AC6 only a successful probe confirms a synthetic restart" do
    for target <- [:service, :runner] do
      checks = evidence(target)
      status = if target == :service, do: :service_failed, else: :runner_failed

      assert %{status: ^status, action: :none, attempts: 0} =
               Recovery.summary(@node, [], @now, checks)

      assert %{action: ^target, result: :recovered, attempts: 1, probe: :passed} =
               simulate(checks)

      assert %{action: ^target, result: :unverified, attempts: 1, probe: :failed} =
               simulate(checks, @policy, :probe_failed)
    end

    assert %{result: :invalid_fixture, attempts: 0} =
             simulate(evidence(:service), @policy, :other)
  end

  test "K78-AC7 at most one retry after five seconds with fresh evidence" do
    checks = evidence(:service)

    assert %{result: :recovered, attempts: 2, retry_after_seconds: 5, probe: :passed} =
             simulate(checks, @policy, :retry)

    assert %{result: :failed, attempts: 2, retry_after_seconds: 5, probe: :not_run} =
             simulate(checks, @policy, :failure)

    old = {"one", DateTime.add(@now, -55), :idle}

    assert %{result: :unknown_runs, attempts: 1} =
             simulate(%{checks | runs: old}, @policy, :retry)

    old_route = {"one", DateTime.add(@now, -55), :reachable}

    assert %{result: :expired_evidence, attempts: 1, probe: :not_run} =
             simulate(%{checks | route: old_route}, @policy, :retry)
  end

  test "K78-AC8 the task only accepts the local example" do
    assert capture_io(fn -> Mix.Tasks.Koba.Recovery.run(["--demo"]) end) =~ "recovered"
    assert_raise Mix.Error, fn -> Mix.Tasks.Koba.Recovery.run(["--demo", "extra"]) end
    assert_raise Mix.Error, fn -> Mix.Tasks.Koba.Recovery.run([]) end
  end
end
