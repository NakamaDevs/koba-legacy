defmodule Koba.Flow.JidoDurableTest do
  @moduledoc """
  What `Jido.Durable` of jido 3.0.0-beta.3 does after a killed process. The table in
  `docs/specs/k48-durable-steps.md` has the results. The writes are committed, as in `Koba.RestartTest`.
  """
  use ExUnit.Case, async: false

  import Koba.AgentFixture, only: [wait_until: 1]

  alias Ecto.Adapters.SQL.Sandbox
  alias Jido.{Durable, Signal}
  alias Koba.{DurableFixture, DurableTimerFixture, Repo}

  setup {Koba.FolderFixture, :folder}

  setup do
    Sandbox.mode(Repo, :auto)
    Repo.delete_all("jido_persistence_records")

    on_exit(fn ->
      Repo.delete_all("jido_persistence_records")
      Sandbox.mode(Repo, :manual)
    end)

    start_supervised!(Koba.Jido)
    :ok
  end

  defp restart do
    :ok = stop_supervised(Koba.Jido)
    start_supervised!(Koba.Jido)
  end

  defp signal!(type, data, id \\ "signal-1") do
    {:ok, signal} = Signal.new(type, data, source: "/koba/test", id: id)
    signal
  end

  defp start(folder, id \\ "proof"),
    do:
      Durable.start(Koba.Jido, DurableFixture, signal!("koba.test.start", %{folder: folder}),
        id: id
      )

  defp ref(id \\ "proof") do
    {:ok, ref} = Durable.ref(Koba.Jido, id)
    ref
  end

  test "K48-AC1 a killed process repeats only the part that did not end", %{tmp_dir: folder} do
    hold = Path.join(folder, "hold")
    File.write!(hold, "")
    pid = spawn(fn -> start(folder) end)

    wait_until(fn ->
      File.exists?(Path.join(folder, "log")) and "second" in DurableFixture.lines(folder)
    end)

    assert {:error, :execution_busy} = Durable.resume(Koba.Jido, ref())

    monitor = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}
    restart()
    File.rm!(hold)

    # Nothing goes on by itself.
    assert {:ok, %{state: state}} = Durable.status(Koba.Jido, ref())
    assert state in [:ready, :running]
    assert DurableFixture.lines(folder) == ~w(first second)

    assert {:ok, %{state: :waiting}} = Durable.resume(Koba.Jido, ref())
    assert DurableFixture.lines(folder) == ~w(first second second)
  end

  test "K48-AC1 a wait keeps its ID, and two equal answers start the next part one time",
       context do
    folder = context.tmp_dir
    assert {:ok, %{state: :waiting, waits: [%{id: wait}]}} = start(folder)
    restart()
    assert {:ok, %{state: :waiting, waits: [%{id: ^wait}]}} = Durable.status(Koba.Jido, ref())

    # The same start again changes nothing.
    assert {:ok, %{state: :waiting}} = start(folder)

    other = signal!("koba.test.answer", %{folder: "other", text: "No"}, "signal-2")
    assert {:error, _} = Durable.signal(Koba.Jido, ref(), wait, other)

    answer = signal!("koba.test.answer", %{folder: folder, text: "Yes"}, "signal-3")
    results = Enum.map(1..2, fn _ -> Durable.signal(Koba.Jido, ref(), wait, answer) end)
    assert [{:ok, %{state: :completed}}, {:ok, %{state: :completed}}] = results

    late = signal!("koba.test.answer", %{folder: folder, text: "Late"}, "signal-4")
    assert {:error, _} = Durable.signal(Koba.Jido, ref(), wait, late)

    assert {:ok, %{answer: "Yes"}} = Durable.result(Koba.Jido, ref())
    assert DurableFixture.lines(folder) == ~w(first second last)
  end

  test "K48-AC1 a timer has its time in the database, and Koba must wake it" do
    signal = signal!("koba.test.start", %{})

    assert {:ok, %{state: :waiting, next_wake_at: 61_000}} =
             Durable.start(Koba.Jido, DurableTimerFixture, signal, id: "timer", now: 1_000)

    restart()
    ref = ref("timer")
    assert {:ok, %{state: :waiting}} = Durable.resume(Koba.Jido, ref, now: 60_999)
    assert {:ok, %{state: :completed}} = Durable.resume(Koba.Jido, ref, now: 61_000)
  end
end
