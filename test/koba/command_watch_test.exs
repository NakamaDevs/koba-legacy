defmodule Koba.CommandWatchTest do
  @moduledoc "No command of an agent waits for a person. See `docs/specs/k43-end-a-command-that-waits.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture

  alias Koba.{Command, Repo, Work}
  alias Koba.Work.{Attempts, Run}

  @moduletag timeout: 120_000

  setup do
    root = agents!()
    test = self()

    Application.put_env(:koba, :notify, fn title, text -> send(test, {:notified, title, text}) end)

    on_exit(fn -> Application.put_env(:koba, :notify, false) end)
    %{root: root}
  end

  defp start!(root, environment \\ []) do
    now = DateTime.utc_now(:second)

    run =
      Repo.insert!(%Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "7",
        title: "Secret title",
        place: "headless",
        mode: "steps",
        clone: Path.join(root, "workspace/repo"),
        folder: ".worktrees/GH-7-search",
        branch: "feat/GH-7-search",
        started_at: now,
        changed_at: now
      })

    {:ok, attempt} = Attempts.start(run, [], 7, "claude")
    {:ok, command} = Work.step_command(run, attempt, "start", "Do the step")
    {output, status} = Command.run(command, env: Work.environment() ++ environment, timeout: 60)
    folder = Path.join(root, "home/.koba/runs/#{run.id}/#{attempt.id}")
    %{folder: folder, output: output, status: status}
  end

  # What the false `claude` does in the step. It starts a command as the real program does: a shell that is its
  # child, that has an open input, and that reads the file of `CLAUDE_ENV_FILE` first.
  defp command!(root, shell, command) do
    File.write!(Path.join(root, "command"), command)
    File.write!(Path.join(root, "aliases"), "alias cp='cp -i' mv='mv -i' ln='ln -i'\n")

    # `do.7` is a child of the false program, so the shell takes its place with `exec`.
    File.write!(Path.join(root, "do.7"), """
    mkfifo '#{root}/input'
    exec 9<> '#{root}/input'
    exec #{shell} -c '#{if shell == "bash", do: "shopt -s expand_aliases;"} . "#{root}/aliases"
    . "$CLAUDE_ENV_FILE"
    eval "$(cat "#{root}/command")"' > '#{root}/command.log' 2>&1 <&9
    """)
  end

  defp slow(folder) do
    for line <-
          folder |> Path.join("events.jsonl") |> File.read!() |> String.split("\n", trim: true),
        %{"event" => "slow", "text" => text} <- [Jason.decode!(line)],
        do: text
  end

  for shell <- ~w(bash zsh), System.find_executable(shell) do
    test "K43-AC1 a command cannot wait for an input, #{shell}", %{root: root} do
      command!(root, unquote(shell), """
      cd '#{root}'; echo new > one; echo old > two; cp one two; cat; echo after
      """)

      started = start!(root)
      assert started.status == 0, started.output
      assert read(root, "command.log") == "after\n"
      assert read(root, "two") == "new\n"
    end
  end

  test "K43-AC2 the own file of the owner also runs", %{root: root} do
    own = Path.join(root, "own file.sh")
    File.write!(own, "OWN=yes")
    command!(root, "bash", ~s(echo "own $OWN"))
    assert %{status: 0} = start!(root, [{"CLAUDE_ENV_FILE", own}])
    assert read(root, "command.log") == "own yes\n"
  end

  test "K43-AC3 a command that does nothing ends, and the session goes on", %{root: root} do
    command!(root, "bash", "sleep 1000 & echo $! > '#{root}/child'; wait; echo rest")
    started = start!(root, [{"KOBA_COMMANDS", "1 2 4 100"}])
    assert started.status == 0, started.output
    refute read(root, "command.log") =~ "rest"
    child = String.trim(read(root, "child"))
    assert {_, 1} = System.cmd("kill", ["-0", child], stderr_to_stdout: true)

    assert [
             "One command does nothing for 2 seconds.",
             "One command did nothing for 4 seconds. Koba ended it, and the step goes on."
           ] = slow(started.folder)
  end

  test "K43-AC4 a command that works does not end", %{root: root} do
    command!(root, "bash", "perl -e '$end = time + 9; 1 while time < $end'; echo rest")
    started = start!(root, [{"KOBA_COMMANDS", "1 4 5 6"}])
    assert started.status == 0, started.output
    assert read(root, "command.log") == "rest\n"
    assert slow(started.folder) == ["One command works for 6 seconds."]
  end

  test "K43-AC5 a server does not end", %{root: root} do
    # The start of the server can take longer than the limit on a busy computer. The new `sleep` programs show
    # work until the server listens, and only then the time without work begins.
    command!(root, "bash", """
    while [ ! -e '#{root}/listens' ]; do sleep 0.2; done &
    perl -MIO::Socket::INET -e '$s = IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1") or die;
      open(my $file, ">", "#{root}/listens") or die; sleep 7'
    echo rest
    """)

    started = start!(root, [{"KOBA_COMMANDS", "1 2 3 100"}])
    assert started.status == 0, started.output
    assert read(root, "command.log") == "rest\n"
    assert slow(started.folder) == []
  end

  test "K43-AC5 one wrong answer about the ports does not end a server", %{root: root} do
    # The first answer is right. The second one, at the limit, does not see the port.
    lsof = System.find_executable("lsof")
    file = Path.join(root, "bin/lsof")

    File.write!(file, """
    #!/bin/sh
    echo look >> '#{root}/lsof.log'
    [ "$(wc -l < '#{root}/lsof.log')" -eq 2 ] && exit 1
    exec #{lsof} "$@"
    """)

    File.chmod!(file, 0o755)

    command!(root, "bash", """
    perl -MIO::Socket::INET -e '$s = IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1"); sleep 9'
    echo rest
    """)

    started = start!(root, [{"KOBA_COMMANDS", "1 3 4 100"}])
    assert started.status == 0, started.output
    assert root |> read("lsof.log") |> String.split() |> length() > 2
    assert read(root, "command.log") == "rest\n"
    assert slow(started.folder) == []
  end

  test "K43-AC6 the owner gets one notification", %{root: root} do
    File.write!(Path.join(root, "do.2"), """
    perl "$(cat '#{root}/run')/event.pl" slow "One command does nothing for 5 minutes."
    """)

    rest!(root, 3)

    ticket = %{
      repository: "example/repo",
      number: 7,
      title: "Secret title",
      url: "https://example.test/7",
      work: [],
      parts: [],
      step: nil
    }

    {:ok, run} = Work.start(ticket, %{"place" => "headless", "mode" => "steps", "step" => "2"})

    look_for(run.id, fn run -> match?([%{state: "done"} | _], Attempts.list(run)) end)
    text = "Step 2: One command does nothing for 5 minutes."
    assert_receive {:notified, "Koba: example/repo 7", ^text}, 5_000
    refute_receive {:notified, _, ^text}, 500
    rests!(root)
    assert :ok = Work.stop(Work.get(run.id))
  end
end
