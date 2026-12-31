defmodule Koba.TestRunTest do
  use ExUnit.Case, async: true

  import Koba.GitFixture

  alias Koba.Command

  # The limit of PostgreSQL is 100, and 3 of them are not for a normal user.
  @connections 97
  @koba 10

  @default "test/koba/runner_test.exs"
  @durable "test/koba/runner_durable_test.exs"

  test "K30-AC6 K85-AC4 the pool has a fixed size, and three runs leave connections for Koba" do
    pool = Koba.Repo.config()[:pool_size]

    assert pool == 8

    # A complete `mise run verify` has some parts, and each part has its own pool. K32-AC3 has the same limit.
    assert parts() == 3
    assert 3 * parts() * pool + @koba < @connections
  end

  describe "the parts of a run" do
    setup do
      root = Path.join(System.tmp_dir!(), "koba-parts-#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(root, "bin"))
      File.cp_r!("scripts", Path.join(root, "scripts"))
      on_exit(fn -> File.rm_rf(root) end)
      %{root: root}
    end

    test "K32-AC4 each file, also a new one, is in exactly one part", %{root: root} do
      files = ["test/koba/new_file_test.exs" | Path.wildcard("test/**/*_test.exs")]
      empty_files!(root, files)

      divided = for part <- 1..parts(), do: files_of(root, part, parts())

      assert Enum.all?(divided, &(&1 != []))
      assert divided |> Enum.concat() |> Enum.sort() == Enum.sort(files)
    end

    # The two files have the same tests, and they are the longest ones. One part with both takes too long.
    # The script only reads the names of the files, so it runs in this copy. A second tree with an empty file for
    # each test file took longer than the limit of a test on a busy computer.
    test "the tests of the runner with and without durable steps are in different parts" do
      both_modes!(File.cwd!())
    end

    test "K32-AC4 the times divide the files, and a file that is gone changes nothing", %{
      root: root
    } do
      write!(
        root,
        "scripts/test_times.txt",
        "# Times\n90 test/gone_test.exs\n9 test/b_test.exs\n"
      )

      for name <- ~w(a b c d), do: write!(root, "test/#{name}_test.exs", "")

      assert files_of(root, 1, 2) == ["test/b_test.exs"]
      assert files_of(root, 2, 2) == ~w(test/a_test.exs test/c_test.exs test/d_test.exs)
    end

    test "K32-AC4 a part without a file is an error, and Mix does not start", %{root: root} do
      mix!(root)
      write!(root, "test/a_test.exs", "")

      assert {output, 1} = part(root, 2, 2)
      assert output =~ "part 2 of 2 has no test file"
      refute File.exists?(Path.join(root, "mix.log"))
    end

    test "K32-AC4 K32-AC8 a part has its files, its status, and a new database", %{root: root} do
      mix!(root)
      docker!(root)
      for name <- ~w(a b), do: write!(root, "test/#{name}_test.exs", "")

      assert {_, 0} = run(root, 2)
      write!(root, "status", "2")
      assert {_, 2} = run(root, 2)

      lines = String.split(read(root, "mix.log"), "\n", trim: true)

      assert [[one, first], [two, second], [three, first], [four, second]] =
               lines
               |> Enum.map(&String.split(&1, " ", parts: 2))
               |> Enum.chunk_every(2)
               |> Enum.flat_map(fn both -> Enum.sort_by(both, &List.last/1) end)

      assert first == "test --warnings-as-errors test/a_test.exs"
      assert second == "test --warnings-as-errors test/b_test.exs"

      names = [one, two, three, four]
      assert Enum.uniq(names) == names
      for name <- names, do: assert(String.starts_with?(name, "koba_test_verify_"))
      # The script ends after the end of its databases.
      assert Enum.sort(removed(root)) == Enum.sort(names)
    end

    test "K83-AC5 verify refuses stories that need changes before it runs tests", %{root: root} do
      tasks!(root)
      write!(root, "fail.stories", "")
      program!(root, "scripts/test_part.sh", "touch unexpected")
      assert {output, status} = mise(root, "verify")
      assert status != 0
      assert output =~ "Stories need formatting"
      refute File.exists?(Path.join(root, "unexpected"))
    end

    test "K32-AC4 verify and checks:test run all parts, and a failed part stops them", %{
      root: root
    } do
      tasks!(root)

      program!(root, "scripts/test_part.sh", """
      echo "$1 $2" >> parts.log
      [ ! -e "fail.$1" ] || exit 3
      """)

      all = for part <- 1..parts(), do: "#{part} #{parts()}"

      for task <- ["verify", "checks:test"] do
        File.rm(Path.join(root, "parts.log"))
        assert {output, 0} = mise(root, task)
        assert Enum.sort(String.split(read(root, "parts.log"), "\n", trim: true)) == all, output
      end

      write!(root, "fail.#{parts()}", "")

      for task <- ["verify", "checks:test"] do
        assert {output, status} = mise(root, task)
        assert status != 0, output
      end
    end

    test "K32-AC4 the failed tests are in the text that Koba keeps", %{root: root} do
      tasks!(root)

      # Part 1 fails first, and the others write much more after it. Part 2 names no failed test.
      program!(root, "scripts/test_part.sh", """
      if [ "$1" = 1 ]; then
        echo "  1) test K1-AC1 the first one (Koba.FirstTest)"
        echo "     test/koba/first_test.exs:7"
        echo > first
        exit 2
      fi
      while [ ! -e first ]; do sleep 0.1; done
      perl -e 'print "a line of another part\\n" x 5000'
      [ "$1" != 2 ] || { echo "== Compilation error =="; exit 1; }
      """)

      for task <- ["verify", "checks:test"] do
        File.rm(Path.join(root, "first"))
        assert {output, status} = mise(root, task)
        assert status != 0
        assert String.length(output) > 100_000

        kept = kept(output)
        assert kept =~ "[1] test/koba/first_test.exs:7 test K1-AC1 the first one (Koba.FirstTest)"
        assert kept =~ "== Compilation error =="
        assert kept =~ "Part 1 of #{parts()}: status 2"
        assert kept =~ "Part 2 of #{parts()}: status 1"
      end
    end

    test "K32-AC4 a long list of failed tests is not longer than the text that Koba keeps", %{
      root: root
    } do
      tasks!(root)
      name = String.duplicate("long ", 60)

      program!(root, "scripts/test_part.sh", """
      for i in $(seq 1 100); do
        echo "  $i) test $i #{name}"
        echo "     test/koba/long_test.exs:$i"
      done
      exit 2
      """)

      assert {output, status} = mise(root, "checks:test")
      assert status != 0

      kept = kept(output)
      assert kept =~ "Failed tests: #{100 * parts()}"
      assert kept =~ "[1] test/koba/long_test.exs:1 test 1 long"
      assert kept =~ ~r/and \d+ more/
      assert kept =~ "Part #{parts()} of #{parts()}: status 2"
    end

    test "K32-AC4 K32-AC8 a stopped run leaves no process and no database", %{root: root} do
      tasks!(root)
      endless_mix!(root)

      # A signal to the script, its sudden end, the stop of Koba, and the failure of another task.
      stops = [
        {:signal, "TERM", 128 + 15},
        {:signal, "INT", 128 + 2},
        {:signal, "KILL", 128 + 9},
        {:task, "checks:test"},
        {:task, "verify"},
        {:secrets, "verify"}
      ]

      for stop <- stops do
        for file <- ~w(mix.log pids docker.log ready), do: File.rm(Path.join(root, file))
        stop!(root, stop)

        pids = root |> read("pids") |> String.split("\n", trim: true)
        databases = root |> read("mix.log") |> String.split("\n", trim: true)
        assert length(pids) == 2 * parts()
        assert length(databases) == parts()

        assert soon?(fn -> Enum.sort(removed(root)) == Enum.sort(databases) end), inspect(stop)
        # The databases go after the processes.
        for pid <- pids, do: refute(running?(pid), inspect(stop))
      end
    end

    test "K32-AC4 the script waits without work and memory after the end of a part", %{root: root} do
      docker!(root)

      # Part 1 leaves a process that holds its output. Part 2 then reads the memory of the script in KB.
      program!(root, "scripts/test_part.sh", """
      if [ "$1" = 1 ]; then
        perl -e 'setpgrp; open my $f, ">", "holds"; close $f; sleep 1' &
        while [ ! -e holds ]; do sleep 0.05; done
        echo "the last line"
        exit 0
      fi
      sleep 4
      ps -o rss= -p "${KOBA_TEST_DATABASE##*_}" > memory
      """)

      assert {output, 0} = run(root, 2)
      assert output =~ "[1] the last line"
      assert root |> read("memory") |> String.trim() |> String.to_integer() < 100_000
    end

    test "K32-AC8 a database that stays is an error", %{root: root} do
      mix!(root)
      program!(root, "bin/docker", "exit 1")
      write!(root, "test/a_test.exs", "")

      assert {output, 1} = run(root, 1)
      assert output =~ "A test database stays: koba_test_verify_1_"
    end

    test "K118-AC26 the start of the database starts nothing when PostgreSQL answers", %{
      root: root
    } do
      docker!(root)

      start = fn words ->
        Command.run(["perl", "scripts/db_start.pl" | words],
          cd: root,
          env: [{"PATH", path(root)}]
        )
      end

      compose = fn port ->
        write!(root, "compose.yaml", """
        services:
          postgres-test:
            image: postgres:18-alpine
            environment:
              POSTGRES_USER: postgres
            ports: ["127.0.0.1:#{port}:5432"]
        """)
      end

      # The server of the tests answers, with and without Docker. So nothing starts.
      compose.(Koba.Repo.config()[:port])
      assert {output, 0} = start.([])
      assert output =~ "PostgreSQL answers already on the port #{Koba.Repo.config()[:port]}"
      refute File.exists?(Path.join(root, "docker.log"))

      # A program that is not PostgreSQL has the port: it does not count. Then Docker starts the service.
      {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
      {:ok, port} = :inet.port(socket)
      spawn_link(fn -> with {:ok, peer} <- :gen_tcp.accept(socket), do: :gen_tcp.close(peer) end)
      compose.(port)
      assert {output, 0} = start.(["postgres-test"])
      assert output =~ "PostgreSQL does not answer on the port #{port}"
      assert read(root, "docker.log") == "compose up -d --wait postgres-test\n"
      :gen_tcp.close(socket)

      # Without Docker, and without an answer, the task fails with the cause.
      File.rm!(Path.join(root, "bin/docker"))

      assert {output, status} =
               Command.run(["perl", "scripts/db_start.pl"],
                 cd: root,
                 env: [{"PATH", "/usr/bin:/bin"}]
               )

      assert status != 0
      assert output =~ "Docker is not there to start PostgreSQL."
    end

    test "K32-AC8 one database of many that stays is an error with its name", %{root: root} do
      mix!(root)
      for name <- ~w(a b c), do: write!(root, "test/#{name}_test.exs", "")

      # As in psql, the status is the one of the last command. `stays` has the number of failures.
      program!(root, "bin/docker", ~S"""
      echo "$*" >> docker.log
      for last; do :; done
      case "$last" in *koba_test_verify_1_*) ;; *) exit 0 ;; esac
      left=$(cat stays)
      [ "$left" -gt 0 ] || exit 0
      echo $((left - 1)) > stays
      exit 1
      """)

      write!(root, "stays", "1000")
      assert {output, 1} = run(root, 3)
      assert [_, name] = Regex.run(~r/^A test database stays: (\S+)$/m, output)
      assert String.starts_with?(name, "koba_test_verify_1_")
      assert root |> removed() |> Enum.uniq() |> length() == 3

      # A second try removes it, and then the run is good.
      write!(root, "stays", "1")
      File.rm!(Path.join(root, "docker.log"))
      assert {output, 0} = run(root, 3)
      refute output =~ "A test database stays"

      assert [2, 1, 1] =
               root |> removed() |> Enum.sort() |> Enum.chunk_by(& &1) |> Enum.map(&length/1)
    end

    test "K32-AC8 a run uses no database and no port of Koba" do
      assert String.starts_with?(Koba.Repo.config()[:database], "koba_test")
      assert KobaWeb.Endpoint.config(:http)[:port] != 4150
    end
  end

  describe "the folder of a run" do
    setup do
      root = Path.join(System.tmp_dir!(), "koba-run-#{System.unique_integer([:positive])}")
      File.mkdir_p!(root)
      on_exit(fn -> File.rm_rf(root) end)
      %{root: root}
    end

    test "K30-AC4 two runs at the same time have different folders", %{root: root} do
      code = """
      run = Koba.FolderFixture.start_run!()
      %{tmp_dir: folder} = Koba.FolderFixture.folder(%{})
      IO.puts(run <> "\\n" <> folder)
      """

      runs = for _ <- 1..2, do: Task.async(fn -> elixir(["-e", code], root) end)

      [[one, first], [two, second]] =
        for {output, status} <- Task.await_many(runs, 60_000) do
          assert status == 0, output
          String.split(output, "\n", trim: true)
        end

      assert one != two
      assert Path.dirname(first) == one
      assert Path.dirname(second) == two

      for folder <- [first, second] do
        assert File.dir?(folder)
        refute String.starts_with?(folder, File.cwd!() <> "/")
      end

      File.rm_rf!(one)
      assert File.dir?(second)
    end

    test "K30-AC5 a run stops when its temporary folder is in a Git repository", %{root: root} do
      outer = repository!(Path.join(root, "outer"), "git@github.com:Example/outer.git")
      temporary = Path.join(outer, "temporary")
      File.mkdir_p!(temporary)

      assert {output, 1} = elixir(["test/test_helper.exs"], temporary)

      assert output =~ "#{temporary}/koba-test-"
      assert output =~ "is in a Git repository"
      # The run did not come to the start of ExUnit, and its folder is gone.
      refute output =~ "ExUnit"
      assert File.ls!(temporary) == []
    end
  end

  defp tasks, do: File.read!("mise.toml")

  # Read the real command that Mise delegates to the check recorder.
  defp parts do
    assert tasks() =~ ~s(run = "perl scripts/verify_check.pl verify:test")
    script = File.read!("scripts/verify_check.pl")

    assert [[_, parts]] =
             Regex.scan(
               ~r/'verify:test'\s*=>\s*\[\[qw\(perl scripts\/test_run\.pl (\d+)\)/,
               script
             )

    String.to_integer(parts)
  end

  defp files_of(root, part, parts) do
    script = ["scripts/test_parts.exs", to_string(part), to_string(parts)]
    assert {output, 0} = Command.run(["elixir" | script], cd: root)
    String.split(output, "\n", trim: true)
  end

  # The real script divides the files of this folder into the real number of parts.
  defp both_modes!(root) do
    parts = parts()
    divided = for part <- 1..parts, do: files_of(root, part, parts)

    [default, durable] =
      for file <- [@default, @durable] do
        found = Enum.filter(divided, &(file in &1))
        assert length(found) == 1, "#{file} is in #{length(found)} parts"
        found
      end

    assert default != durable, "both modes are in the same part"
  end

  defp part(root, part, parts) do
    script = ["scripts/test_part.sh", to_string(part), to_string(parts)]
    Command.run(["sh" | script], cd: root, env: [{"PATH", path(root)}])
  end

  defp run(root, parts) do
    script = ["scripts/test_run.pl", to_string(parts)]
    Command.run(["perl" | script], cd: root, env: [{"PATH", path(root)}])
  end

  defp mise(root, task, timeout \\ 60) do
    # No setting of this computer, and no variable of the run around this test.
    Command.run(["mise", "run", task],
      cd: root,
      timeout: timeout,
      env: [
        {"PATH", path(root)},
        {"MISE_TRUSTED_CONFIG_PATHS", "/"},
        {"MISE_GLOBAL_CONFIG_FILE", Path.join(root, "no-settings.toml")},
        {"MISE_YES", "1"},
        # The line of the complete checks of this computer (#152) is not for a test: a real check of the
        # owner would hold this test until its time limit. The test has its own lock and its own records.
        {"XDG_CACHE_HOME", Path.join(root, "cache")}
      ]
    )
  end

  test "#152 a second complete check waits in the line, and then it runs", context do
    %{tmp_dir: root} = Koba.FolderFixture.folder(context)
    File.mkdir_p!(Path.join(root, "scripts"))
    File.mkdir_p!(Path.join(root, "cache/koba"))
    File.cp!("scripts/verify_check.pl", Path.join(root, "scripts/verify_check.pl"))
    write!(root, "scripts/test_run.pl", "print qq(The parts ran.\\n);\n")
    lock = Path.join(root, "cache/koba/verify.lock")

    # Another check holds the lock until the file `free` is there.
    holder =
      Port.open({:spawn_executable, System.find_executable("perl")}, [
        :binary,
        :exit_status,
        args: [
          "-e",
          ~S"""
          use Fcntl qw(LOCK_EX);
          open(my $lock, '+>>', $ARGV[0]) or die;
          flock($lock, LOCK_EX) or die;
          { my $old = select($lock); $| = 1; select($old); }
          print {$lock} "process 1 in /another/folder\n";
          $| = 1;
          print "held\n";
          select(undef, undef, undef, 0.05) until -e $ARGV[1];
          """,
          lock,
          Path.join(root, "free")
        ]
      ])

    assert_receive {^holder, {:data, "held\n"}}, 30_000
    {:os_pid, held} = Port.info(holder, :os_pid)

    check =
      Port.open({:spawn_executable, System.find_executable("perl")}, [
        :binary,
        :exit_status,
        {:line, 1_000},
        cd: root,
        # A run of the tests without the line, for example for a measurement, does not turn this test off.
        env: [
          {~c"XDG_CACHE_HOME", String.to_charlist(Path.join(root, "cache"))},
          {~c"KOBA_VERIFY_NO_LOCK", false}
        ],
        args: ["scripts/verify_check.pl", "verify:test"]
      ])

    # A process that still waits after a failure of this test would hold the output of the run.
    {:os_pid, waiting} = Port.info(check, :os_pid)

    on_exit(fn ->
      System.cmd("kill", [to_string(held), to_string(waiting)], stderr_to_stdout: true)
    end)

    assert_receive {^check, {:data, {:eol, waits}}}, 30_000

    assert waits ==
             "Another complete check works on this computer: process 1 in /another/folder. This one waits in the line."

    # The parts did not start.
    refute_received {^check, {:data, {:eol, "The parts ran."}}}

    # The page reads the check that works and the line from the files of the script.
    line = Koba.RunsReview.CheckLine.read(Path.join(root, "cache/koba"))
    assert %{process: "1", folder: "/another/folder"} = line.works
    assert [%{process: process}] = line.waits
    assert process == to_string(waiting)

    File.write!(Path.join(root, "free"), "")
    assert_receive {^check, {:data, {:eol, "The other check ended after " <> _}}}, 30_000
    assert_receive {^check, {:data, {:eol, "The parts ran."}}}, 30_000
    assert_receive {^check, {:exit_status, 0}}, 30_000

    # A file of a process that is gone is no check.
    assert Koba.RunsReview.CheckLine.read(Path.join(root, "cache/koba")) == %{
             works: nil,
             waits: []
           }
  end

  # The tasks are the real ones. Only their programs are false, and they need no tool.
  defp tasks!(root) do
    write!(root, "mise.toml", Regex.replace(~r/^\[tools\].*?(?=^\[)/ms, tasks(), ""))
    docker!(root)
    program!(root, "bin/mix", "exit 0")
    program!(root, "bin/gitleaks", "exit 0")

    program!(root, "bin/elixir", """
    [ "$*" = "scripts/stories.exs format --check" ] || exit 2
    [ ! -f fail.stories ] || { echo 'Stories need formatting'; exit 1; }
    """)
  end

  # This false Mix writes its database and its arguments.
  defp mix!(root) do
    program!(root, "bin/mix", """
    echo "$KOBA_TEST_DATABASE $*" >> mix.log
    [ ! -e status ] || exit "$(cat status)"
    """)
  end

  # Its tests do not end, and they have a child in another process group. `ready` comes with the last one.
  defp endless_mix!(root) do
    # The real one is not in the PATH that mise gives here.
    program!(root, "bin/elixir", ~S(echo "test/$2_test.exs"))

    program!(root, "bin/mix", """
    [ "$1" = test ] || exit 0
    perl -e 'setpgrp; sleep 300' &
    printf '%s\\n%s\\n' $$ $! >> pids
    echo "$KOBA_TEST_DATABASE" >> mix.log
    [ "$(wc -l < mix.log)" -lt #{parts()} ] || echo > ready
    wait
    """)
  end

  # This false Docker writes the commands for the database.
  defp docker!(root), do: program!(root, "bin/docker", ~S(echo "$*" >> docker.log))

  defp removed(root) do
    case File.read(Path.join(root, "docker.log")) do
      {:ok, text} ->
        for [_, name] <- Regex.scan(~r/drop database if exists "(\w+)"/, text), do: name

      _ ->
        []
    end
  end

  defp stop!(root, {:signal, signal, status}) do
    run = Task.async(fn -> run(root, parts()) end)
    assert soon?(fn -> File.exists?(Path.join(root, "ready")) end)
    # The number of the script is in the name of its databases.
    [name | _] = root |> read("mix.log") |> String.split("\n")
    {_, 0} = System.cmd("kill", ["-#{signal}", name |> String.split("_") |> List.last()])
    assert {_, ^status} = Task.await(run, 60_000)
  end

  # Koba stops a program when its caller ends. A passed limit does the same.
  defp stop!(root, {:task, task}) do
    {:ok, run} = Task.start(fn -> mise(root, task) end)
    assert soon?(fn -> File.exists?(Path.join(root, "ready")) end)
    Process.exit(run, :kill)
  end

  defp stop!(root, {:secrets, task}) do
    program!(root, "bin/gitleaks", "while [ ! -e ready ]; do sleep 0.1; done; exit 1")
    assert {_, status} = mise(root, task)
    assert status != 0
  end

  # The same number of characters as in Koba.Tasks.Checks and in Koba.Work.Handoff.
  defp kept(output), do: output |> Koba.Tasks.Checks.clean() |> String.slice(-6_000, 6_000)

  defp running?(pid) do
    {state, _} = System.cmd("ps", ["-o", "stat=", "-p", pid])
    state != "" and not String.starts_with?(state, "Z")
  end

  defp soon?(done?), do: Enum.any?(1..300, fn _ -> done?.() or (:timer.sleep(100) && false) end)

  defp path(root), do: Path.join(root, "bin") <> ":" <> System.get_env("PATH")

  defp program!(root, name, text) do
    write!(root, name, "#!/bin/sh\n" <> text <> "\n")
    File.chmod!(Path.join(root, name), 0o755)
  end

  defp write!(root, name, text) do
    path = Path.join(root, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, text)
  end

  # One empty file for each name. Each folder is made one time, because each call for a file waits for the one
  # file process of the virtual machine, and all tests that run at the same time use it.
  defp empty_files!(root, names) do
    for folder <- names |> Enum.map(&Path.dirname/1) |> Enum.uniq(),
        do: File.mkdir_p!(Path.join(root, folder))

    for name <- names, do: File.write!(Path.join(root, name), "")
  end

  defp read(root, name), do: File.read!(Path.join(root, name))

  # A second Elixir, without mix and without a database.
  defp elixir(arguments, temporary) do
    code = Path.dirname(to_string(:code.which(Koba.GitFixture)))

    System.cmd("elixir", ["-pa", code | arguments],
      env: [{"TMPDIR", temporary}],
      stderr_to_stdout: true
    )
  end
end
