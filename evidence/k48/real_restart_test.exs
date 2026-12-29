defmodule Koba.RealRestartTest do
  @moduledoc """
  Stops and starts a real Koba, in its own process with its own port and database, in the middle of each
  kind of step. The programs `claude`, `gh`, `mise`, and `rex` are synthetic. It is not a part of the
  tests, because it starts Koba 7 times:

      KOBA_TEST_DATABASE=koba_test_real mix test evidence/k48/real_restart_test.exs
  """
  use ExUnit.Case, async: false

  import Koba.AgentFixture, only: [question: 0, read: 2, wait_until: 2]
  import Koba.StepsFixture

  alias Koba.{Command, Repo, Work}
  alias Koba.Work.{Attempts, Questions}

  @moduletag timeout: 600_000
  @port "4177"

  setup do
    # The other Koba reads these writes.
    committed!()
    root = durable!()
    # Only the other Koba works.
    off!()
    %{root: root}
  end

  defp start!(root) do
    File.rm(Path.join(root, "started"))
    log = File.stream!(Path.join(root, "koba.log"), [:append])

    spawn(fn ->
      # An own process group, as `scripts/local.pl` gives to the Koba of the owner.
      group = ["-e", "setpgrp(0, 0); exec @ARGV or die"]
      koba = ["mix", "run", "--no-start", "--no-compile", "evidence/k48/koba.exs", root, @port]

      System.cmd("perl", group ++ koba,
        into: log,
        stderr_to_stdout: true,
        env: [{"MIX_ENV", "test"}]
      )
    end)

    until!(root, fn -> File.exists?(Path.join(root, "started")) end)
    pid = read(root, "started")
    on_exit(fn -> System.cmd("kill", ["-9", pid], stderr_to_stdout: true) end)
    pid
  end

  defp until!(root, check) do
    wait_until(check, 4_000)
  rescue
    error ->
      IO.puts(Enum.join(Enum.take(lines(root, "koba.log"), -60), "\n"))
      reraise error, __STACKTRACE__
  end

  # TERM goes to Koba, as in `scripts/local.pl`. KILL goes to its whole group, and the programs of the steps
  # are not in it.
  defp stop!(pid, signal) do
    {group, 0} = Command.run(["ps", "-o", "pgid=", "-p", pid])
    {own, 0} = Command.run(["ps", "-o", "pgid=", "-p", System.pid()])
    assert String.trim(group) != String.trim(own)
    whom = if signal == "KILL", do: "-" <> String.trim(group), else: pid
    {_, 0} = Command.run(["kill", "-s", signal, "--", whom])
    wait_until(fn -> elem(Command.run(["kill", "-0", pid]), 1) != 0 end, 1_000)
  end

  # Koba stops while the step works. The step ends without Koba, and then Koba starts again.
  defp through!(root, run, pid, step, signal) do
    until!(root, fn -> File.exists?(Path.join(root, "in.#{step}")) end)
    attempt = List.last(Attempts.list(run))
    assert {attempt.step, attempt.finished_at} == {step, nil}
    stop!(pid, signal)
    File.rm!(Path.join(root, "wait.#{step}"))
    [folder] = processes(run)
    wait_until(fn -> File.exists?(Path.join(folder, "status")) end, 1_000)
    assert Repo.get(Work.Attempt, attempt.id).finished_at == nil
    IO.puts("Step #{step}: Koba stopped with #{signal}, and the step ended without Koba")
    start!(root)
  end

  defp wait(root, step) do
    File.write!(Path.join(root, "wait.#{step}"), "")
    ~s(touch "#{root}/in.#{step}"; while [ -e "#{root}/wait.#{step}" ]; do sleep 0.05; done)
  end

  test "K48-AC2 K48-AC3 K48-AC5 a stop in the middle of each kind of step", %{root: root} do
    program = ~s(echo released >> "#{root}/acts"; #{wait(root, 17)})
    run = middle!(root, "headless", %{".koba/steps/17.md" => "Program: #{program}"})

    File.write!(Path.join(root, "do.7"), "\n" <> wait(root, 7) <> "\n", [:append])
    File.write!(Path.join(root, "do.10"), wait(root, 10) <> "\n")
    File.write!(Path.join(root, "bin/mise"), "\n" <> wait(root, 9) <> "\n", [:append])
    hook = Path.join(root, "source/.git/hooks/post-receive")
    File.mkdir_p!(Path.dirname(hook))
    File.write!(hook, ~s(#!/bin/sh\ncat >> "#{root}/pushes"\n#{wait(root, 12)}\n))
    File.chmod!(hook, 0o755)

    asked = Map.merge(question(), %{"reason" => "product_choice", "needed_step" => 8})
    handoff = root |> read("handoff.7") |> Jason.decode!() |> Map.put("questions", [asked])
    File.write!(Path.join(root, "handoff.7"), Jason.encode!(handoff))

    # The first start also begins the run.
    pid = start!(root)
    pid = through!(root, run, pid, 7, "KILL")

    until!(root, fn -> Work.get(run.id).state == "waits" and Questions.open(run) != [] end)
    stop!(pid, "TERM")
    pid = start!(root)
    [question] = Questions.open(run)
    File.write!(Path.join(root, "answer.new"), "#{question.id}\nCSV")
    File.rename!(Path.join(root, "answer.new"), Path.join(root, "answer"))
    IO.puts("Question: Koba stopped with TERM, started, and got the answer")

    pid = through!(root, run, pid, 9, "TERM")
    pid = through!(root, run, pid, 10, "KILL")
    pid = through!(root, run, pid, 12, "TERM")
    pid = through!(root, run, pid, 17, "KILL")

    until!(root, fn -> match?(%{state: "waits", step: 20}, Work.get(run.id)) end)
    stop!(pid, "TERM")

    IO.inspect(steps(run), label: "Attempts")
    IO.inspect(lines(root, "claude.steps"), label: "Sessions")
    IO.inspect(length(lines(root, "pushes")), label: "Pushes")
    IO.inspect(lines(root, "acts"), label: "Actions")

    assert Enum.drop(steps(run), 4) == [
             {6, "program", "done"},
             {7, "claude", "done"},
             {8, "program", "done"},
             {9, "program", "done"},
             {10, "claude", "done"},
             {12, "program", "done"},
             {17, "program", "done"}
           ]

    assert lines(root, "claude.steps") == ["7", "10"]
    assert lines(root, "acts") == ["released"]
    assert [_] = lines(root, "pushes")
  end
end
