defmodule Koba.CommandTest do
  use ExUnit.Case, async: false

  alias Koba.Command

  defp gone?(pid) do
    Enum.any?(1..50, fn _ ->
      {_, status} = System.cmd("kill", ["-0", pid], stderr_to_stdout: true)
      status != 0 or (:timer.sleep(100) && false)
    end)
  end

  test "gives the output, the errors, and the status" do
    assert {"one\ntwo\n", 3} = Command.run(["sh", "-c", "echo one; echo two >&2; exit 3"])
    assert {_, 127} = Command.run(["no-such-program"])
  end

  test "the PATH in the variables finds the program" do
    folder = Path.join(System.tmp_dir!(), "command-#{System.unique_integer([:positive])}")
    File.mkdir!(folder)
    on_exit(fn -> File.rm_rf!(folder) end)

    # This name is also a program of the system.
    File.write!(Path.join(folder, "date"), "#!/bin/sh\necho false\n")
    File.chmod!(Path.join(folder, "date"), 0o755)

    path = folder <> ":" <> System.get_env("PATH")
    assert {"false\n", 0} = Command.run(["date"], env: [{"PATH", path}])
    assert {_, 0} = Command.run(["sh", "-c", "exit 0"], env: [{"PATH", folder}])
  end

  test "K12-AC5 a program gets no key of Koba" do
    System.put_env("KOBA_SYNTHETIC_KEY", "synthetic")
    on_exit(fn -> System.delete_env("KOBA_SYNTHETIC_KEY") end)

    {output, 0} = Command.run(["env"], env: [{"MORE", "yes"}])
    names = for line <- String.split(output, "\n", trim: true), do: hd(String.split(line, "="))

    assert "PATH" in names
    assert "MORE" in names
    refute "KOBA_SYNTHETIC_KEY" in names
    refute "SSH_AUTH_SOCK" in names
  end

  test "K32-AC1 the end of a program ends the wait at once" do
    times =
      for _ <- 1..20 do
        {time, result} = :timer.tc(fn -> Command.run(["sh", "-c", "echo out; exit 3"]) end)
        assert result == {"out\n", 3}
        div(time, 1000)
      end

    # A look each 0.1 s is only for a signal that comes too early.
    assert Enum.min(times) < 100, "The times in ms: #{inspect(times)}"
  end

  test "K32-AC1 the output directly before the end is complete" do
    code = ~s(print "x" x 150_000, "end"; exit 4)

    for _ <- 1..5 do
      assert {output, 4} = Command.run(["perl", "-e", code])
      assert byte_size(output) == 150_003
      assert String.ends_with?(output, "xend")
    end
  end

  test "K32-AC2 a passed limit ends the program and its children" do
    file = Path.join(System.tmp_dir!(), "koba-pid-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm(file) end)

    # The child is in its own process group, so a signal to the group does not end it.
    child = ~s(setpgrp; open F, ">", shift; print F $$; close F; sleep 60)
    code = ~s(perl -e '#{child}' "#{file}" & wait)

    assert {_, 124} = Command.run(["sh", "-c", code], timeout: 2)
    assert gone?(File.read!(file))
  end

  test "a time limit ends the program" do
    assert {_, 124} = Command.run(["sleep", "30"], timeout: 0)
  end

  # Also for K32-AC2: the other end of a program.
  test "K12-AC7 the programs end with the process that started them" do
    file = Path.join(System.tmp_dir!(), "koba-pid-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm(file) end)

    pid = spawn(fn -> Command.run(["sh", "-c", ~s(sleep 60 & echo $! > "#{file}"; wait)]) end)

    child =
      Enum.find_value(1..50, fn _ ->
        case File.read(file) do
          {:ok, text} when text != "" -> String.trim(text)
          _ -> :timer.sleep(100) && nil
        end
      end)

    assert child
    Process.exit(pid, :kill)
    assert gone?(child)
  end
end
