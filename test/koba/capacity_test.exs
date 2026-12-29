defmodule Koba.CapacityTest do
  # The summary reads the samples of the work from the database (#136), so each test owns a connection.
  use Koba.DataCase, async: false

  alias Koba.Work.{Capacity, Heavy, Run, Sampler}

  @sample %{processor: 20, load: 89.0, cores: 10, memory: :normal}
  @here %Run{id: "1", number: "1", repository: "example/app"}
  @there %Run{id: "2", server: "other", number: "2", repository: "example/app"}
  @limits {6, 60}

  test "K61-AC8 the local load profile expires and never learns from pressure" do
    calm = %{@sample | load: 2.0}
    first = Capacity.profile([], calm, 0)
    second = Capacity.profile(first, %{calm | load: 4.0}, 1_000)
    third = Capacity.profile(second, %{calm | load: 8.0}, 2_000)
    assert Capacity.load_limit(second, 10) == 60
    assert Capacity.load_limit(third, 10) == 14
    assert Capacity.profile(third, %{@sample | processor: 85}, 3_000) == third
    assert Capacity.profile(third, %{@sample | memory: :warning}, 3_000) == third
    assert Capacity.profile(third, @sample, 63_000) == [{63_000, 89.0}]
    assert Capacity.load_limit([{0, 90.0}, {1, 90.0}, {2, 90.0}], 10) == 60
    assert length(Enum.reduce(1..20, [], &Capacity.profile(&2, calm, &1))) == 12

    profiled = Map.put(calm, :load_limit, 14)
    assert %{load_limit: 14} = Capacity.summary(profiled, {nil, nil}, [], [])
    assert %{load_limit: 30} = Capacity.summary(profiled, {nil, 30}, [], [])

    assert %{target: 1, cause: :slow, duration_ms: 3_000} =
             Capacity.summary(Map.put(profiled, :duration_ms, 3_000), {nil, nil}, [], [])

    assert {:load, 14} =
             Heavy.reason(@here, %{profiled | processor: 81, load: 17.0}, [], [], {nil, nil})
  end

  test "K61-AC5 automatic capacity follows the local profile and limits an unknown server" do
    assert %{maximum: 20, automatic: true, target: 4, cores: 10} =
             Capacity.summary(@sample, {nil, 60}, [], [])

    assert %{target: 8} = Capacity.summary(%{@sample | cores: 20}, {nil, 120}, [], [])
    assert %{target: 20} = Capacity.summary(%{@sample | cores: 100}, {nil, 600}, [], [])
    assert %{automatic: false, target: 2} = Capacity.summary(@sample, {2, 60}, [], [])
    assert {:places, _} = Heavy.reason(@there, @sample, [{@there, 9}], [], {nil, 60})
    assert nil == Heavy.reason(@there, @sample, [{@there, 9}], [], {2, 60})

    assert [%{server: "other", running: 1, waiting: 1, target: 1, available: 0}] =
             Capacity.summary(@sample, {nil, 60}, [{@there, 9}, {@here, 9}], [@there]).remote
  end

  test "K61-AC6 space and memory limit new starts, and old readings expire" do
    assert :critical == Capacity.disk(2 * 1024 * 1024 - 1)
    assert :warning == Capacity.disk(2 * 1024 * 1024)
    assert :normal == Capacity.disk(8 * 1024 * 1024)
    assert :critical == Capacity.memory(49, 1000)
    assert :warning == Capacity.memory(50, 1000)
    assert :normal == Capacity.memory(150, 1000)
    assert :unknown == Capacity.memory(10, 0)

    full = Map.put(@sample, :disk, :critical)
    assert {:capacity, :disk} == Heavy.reason(@here, full, [], [], @limits)
    assert nil == Heavy.reason(@there, full, [], [], @limits)

    assert %{target: 1, cause: :disk_warning} =
             Capacity.summary(%{full | disk: :warning}, @limits, [], [])

    assert %{target: 1, cause: :unknown, processor: nil} =
             Capacity.summary(Map.put(full, :stale, true), @limits, [], [])
  end

  test "K61-AC1 use free CPU and protect the local host without holding a remote one" do
    working = [{@there, 9}, {@here, 12}]

    assert %{target: 4, running: 1, available: 3, waiting: 1} =
             Capacity.summary(@sample, @limits, working, [@here, @there])

    assert %{target: 2} = Capacity.summary(@sample, {2, 60}, [], [])
    assert Heavy.reason(@here, @sample, [], [], @limits) == nil
    busy = %{@sample | processor: 82}
    assert {:load, 60} = Heavy.reason(@here, busy, [], [], @limits)
    assert Heavy.reason(@there, busy, [], [], @limits) == nil

    assert {:capacity, :memory} =
             Heavy.reason(@here, %{@sample | memory: :critical}, [], [], @limits)

    assert %{target: 1, available: 0} =
             Capacity.summary(%{@sample | memory: :warning}, @limits, working, [])

    assert %{target: 1, running: 2, available: 0} =
             Capacity.summary(%{@sample | processor: 79}, @limits, [{@here, 9}, {@here, 16}], [])

    assert Heavy.reason(@here, @sample, [], [@there], @limits) == nil
    assert {:turn, 1} = Heavy.reason(@here, @sample, [], [%{@here | id: "a"}, @here], @limits)
  end

  test "K61-AC2 sustained CPU pressure and recovery require two readings" do
    spike = %{@sample | processor: 98, load: 1.0}
    first = Capacity.observe(spike, nil)
    second = Capacity.observe(spike, first)
    better = Capacity.observe(@sample, second)
    calm = Capacity.observe(@sample, better)
    assert %{target: 1} = Capacity.summary(first, @limits, [], [])
    assert {:capacity, :saturated} = Heavy.reason(@here, second, [], [], @limits)
    assert {:capacity, :recovering} = Heavy.reason(@here, better, [], [], @limits)
    assert Heavy.reason(@here, calm, [], [], @limits) == nil
    assert Heavy.reason(@there, second, [], [], @limits) == nil

    assert %{target: 1, cause: :unknown} =
             Capacity.summary(%{processor: nil, load: nil}, @limits, [], [])

    assert %{target: 1} = Capacity.summary(Map.put(@sample, :stale, true), @limits, [], [])
    assert %{target: 1} = Capacity.summary(%{@sample | processor: 79}, @limits, [], [])
    assert Heavy.text(9, {:capacity, :recovering}) =~ "Step 9"
  end

  test "K61-AC9 repeated CPU pressure matters even when the load average is low" do
    busy = %{@sample | processor: 84, load: 1.0}
    first = Capacity.observe(busy, nil)
    second = Capacity.observe(%{busy | processor: 91}, first)
    third = Capacity.observe(busy, second)

    assert %{target: 1} = Capacity.summary(first, @limits, [], [])
    assert %{target: 1} = Capacity.summary(second, @limits, [], [])
    assert %{target: 0, cause: :saturated} = Capacity.summary(third, @limits, [], [])
    assert Heavy.reason(@there, third, [], [], @limits) == nil

    better = Capacity.observe(@sample, third)
    assert %{target: 0, cause: :recovering} = Capacity.summary(better, @limits, [], [])
    assert %{target: 4} = Capacity.summary(Capacity.observe(@sample, better), @limits, [], [])

    assert %{target: 1} =
             Capacity.summary(Capacity.observe(busy, %{processor: nil}), @limits, [], [])
  end

  test "K61-AC3 clients do not run a measurement for each request" do
    parent = self()

    measure = fn ->
      send(parent, {:sampling, self()})

      receive do
        :finish -> @sample
      end
    end

    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    server = start_supervised!({Sampler, measure: measure})
    assert %{processor: nil} = Sampler.read()
    assert_receive {:sampling, pid}, 1_000
    assert %{processor: nil} = Sampler.read()
    refute_received {:sampling, _}
    ref = Process.monitor(pid)
    send(pid, :finish)
    assert_receive {:DOWN, ^ref, :process, _, :normal}, 1_000
    assert %{processor: 20} = Sampler.read()
    assert %{processor: 20} = Sampler.read()
    refute_received {:sampling, _}
    assert server == Process.whereis(Sampler)
  end

  @tag :capture_log
  test "K61-AC3 a failed measurement cannot end the sampler" do
    parent = self()

    measure = fn ->
      send(parent, {:sampling, self()})

      receive do
        :fail -> exit(:sensor_failure)
      end
    end

    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    server = start_supervised!({Sampler, measure: measure})
    _ = Sampler.read()
    assert_receive {:sampling, pid}, 1_000
    ref = Process.monitor(pid)
    send(pid, :fail)
    assert_receive {:DOWN, ^ref, :process, _, _}, 1_000
    assert %{processor: nil} = Sampler.read()
    assert server == Process.whereis(Sampler)
  end

  test "K61-AC3 a read-only server does not sample the computer" do
    Koba.ServerFixture.server!()
    parent = self()
    start_supervised!({Sampler, measure: fn -> send(parent, :sampled) end})
    assert %{processor: nil} = Sampler.read()
    refute_received :sampled
  end

  test "K61-AC3 an expired sample drops the last CPU and disk limits" do
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    server = start_supervised!({Sampler, measure: fn -> @sample end})
    expired = System.monotonic_time(:millisecond) - 16_000

    :sys.replace_state(server, fn state ->
      %{state | sample: {expired, Map.put(@sample, :disk, :critical)}}
    end)

    assert %{processor: nil, load: nil, age: age} = Sampler.read()
    assert age >= 16
  end
end
