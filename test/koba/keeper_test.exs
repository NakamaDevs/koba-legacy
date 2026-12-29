defmodule Koba.KeeperTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Koba.Keeper

  # A part that tells its start, and that ends when the test says so.
  defp part(answer) do
    test = self()

    start = fn ->
      send(test, {:start, System.monotonic_time(:millisecond)})
      answer.(test)
    end

    %{id: :part, start: {:erlang, :apply, [start, []]}}
  end

  defp starts(count) do
    for _ <- 1..count do
      assert_receive {:start, at}, 5_000
      at
    end
  end

  test "K46-AC4 K46-AC8 a part that never starts does not end the others" do
    log =
      capture_log(fn ->
        part = part(fn _ -> {:error, {%RuntimeError{message: "private"}, []}} end)
        children = [{Keeper, {part, 20, 200}}, {Agent, fn -> 1 end}]

        supervisor =
          start_supervised!(%{
            id: :top,
            start: {Supervisor, :start_link, [children, [strategy: :one_for_one]]}
          })

        times = starts(7)
        waits = Enum.zip_with(tl(times), times, &(&1 - &2))
        # 20, 40, 80, 160, and then 200 ms.
        for {wait, least} <- Enum.zip(waits, [20, 40, 80, 160, 200, 200]),
            do: assert(wait >= least)

        assert Supervisor.count_children(supervisor).active == 2
      end)

    assert log =~ "RuntimeError"
    refute log =~ "private"
  end

  test "K46-AC4 a part that ends starts again" do
    capture_log(fn ->
      part =
        part(fn test ->
          {:ok, pid} = Agent.start_link(fn -> 1 end)
          send(test, {:pid, pid})
          {:ok, pid}
        end)

      start_supervised!({Keeper, {part, 10, 100}})

      for _ <- 1..6 do
        assert_receive {:pid, pid}, 5_000
        Process.exit(pid, :kill)
      end

      assert_receive {:pid, last}, 5_000
      ref = Process.monitor(last)
      stop_supervised!(:part)
      assert_receive {:DOWN, ^ref, :process, _, :shutdown}
    end)
  end
end
