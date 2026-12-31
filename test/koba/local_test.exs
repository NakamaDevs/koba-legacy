defmodule Koba.LocalTest do
  @moduledoc """
  `scripts/local.pl` of `docs/specs/k51-fast-restart.md`, with small programs in place of the releases, Docker,
  and mise. `evidence/k51/NOTES.md` has the proof with a real release and a real database.
  """
  use ExUnit.Case, async: true

  alias Koba.GitFixture

  @script Path.expand("scripts/local.pl")
  @moduletag timeout: 180_000

  # It answers as a release: `eval` for the database, and `start` with a page.
  @release ~S"""
  #!/usr/bin/perl
  use strict; use warnings; use IO::Socket::INET;
  my $here = $0; $here =~ s{/bin/koba\z}{};
  my $root = "$here/../..";
  sub read_ { open(my $f, '<', $_[0]) or return ''; local $/; my $t = <$f>; return $t }
  sub log_ { open(my $f, '>>', "$root/log"); print $f "@_\n" }
  if ($ARGV[0] eq 'eval') {
    if ($ARGV[1] =~ /look/) { print 'KOBA-LOOK ', read_("$here/look"), "\n"; exit }
    log_("migrate $ENV{KOBA_RELEASE}");
    exit 1 if -e "$here/migration_fails";
    exit;
  }
  log_("start $ENV{KOBA_RELEASE} $ENV{RELEASE_DISTRIBUTION} " . length($ENV{SECRET_KEY_BASE}));
  exit 3 if -e "$here/fails";
  $SIG{TERM} = sub { log_("term $ENV{KOBA_RELEASE}"); exit 0 };
  my $s = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => $ENV{PORT}, Listen => 9, ReuseAddr => 1) or exit 4;
  while (1) {
    my $c = $s->accept or next;
    while (<$c>) { last if /^\r?$/ }
    my $b = qq(<footer id="koba-version">\n Koba $ENV{KOBA_RELEASE}\n</footer>);
    print $c "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: " . length($b) . "\r\n\r\n$b";
    close $c;
  }
  """

  @docker ~S"""
  #!/bin/sh
  echo "docker $*" >> "$KOBA_LOCAL/log"
  case "$*" in
    *" port postgres"*) echo 127.0.0.1:54391 ;;
    *"SELECT count"*) echo 1 ;;
    *to_regclass*) echo t ;;
    *pg_dump*) [ ! -e "$KOBA_LOCAL/no_backup" ] && echo data ;;
    *"pg_restore --list"*) echo "1; TABLE DATA public schema_migrations postgres" ;;
  esac
  """

  setup do
    root =
      Path.join(
        System.tmp_dir!(),
        "koba-local-#{System.unique_integer([:positive])}-#{System.pid()}"
      )

    folder = Path.join(root, "local")
    source = Path.join(root, "origin")
    File.mkdir_p!(Path.join(root, "bin"))
    File.mkdir_p!(source)
    on_exit(fn -> File.rm_rf!(root) end)
    program!(Path.join(root, "bin/docker"), @docker)
    program!(Path.join(root, "bin/mise"), "#!/bin/sh\nexit 1\n")

    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)

    context = %{root: root, folder: folder, source: source, port: port}
    git!(context, ["init", "-q", "-b", "main"])
    old = version!(context, "1.0.0")
    File.mkdir_p!(folder)
    {_, 0} = System.cmd("chmod", ["700", folder])

    settings = Path.join(folder, "settings")
    File.write!(settings, "PORT=#{port}\nSECRET_KEY_BASE=invented-secret\n")
    File.chmod!(settings, 0o600)
    Map.put(context, :old, old)
  end

  defp program!(path, text) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, text)
    File.chmod!(path, 0o755)
  end

  defp git!(context, arguments), do: GitFixture.git!(context.source, arguments)

  # A release tag, and its build when `built?`.
  defp version!(context, version, look \\ %{}, built? \\ true) do
    File.write!(Path.join(context.source, "mix.exs"), ~s(version: "#{version}"\n))
    git!(context, ["add", "."])
    git!(context, ["commit", "-qm", version])
    git!(context, ["tag", "v#{version}"])
    name = "#{version}-#{String.slice(git!(context, ["rev-parse", "HEAD"]), 0, 7)}"

    if built? do
      program!(Path.join(context.folder, "versions/#{name}/bin/koba"), @release)
      look!(context, name, look)
    end

    name
  end

  defp look!(context, name, look) do
    usual = %{
      new: [],
      unknown: [],
      work: [],
      flow: 0,
      database: "koba_dev",
      host: "localhost",
      port: 54_391
    }

    File.write!(file(context, "versions/#{name}/look"), Jason.encode!(Map.merge(usual, look)))
  end

  defp file(context, name), do: Path.join(context.folder, name)
  defp log(context), do: context |> file("log") |> File.read!()

  defp environment(context) do
    [
      {"KOBA_LOCAL", context.folder},
      {"KOBA_LOCAL_SOURCE", context.source},
      # A test asks 1Password nothing.
      {"OSHABERI_API_TOKEN", ""},
      {"KOBA_LOCAL_WAIT", "answer=15,stay=0.3,pause=0.05"},
      {"PATH", Path.join(context.root, "bin") <> ":" <> System.get_env("PATH")}
    ]
  end

  defp local(context, arguments),
    do:
      System.cmd("perl", [@script | arguments],
        env: environment(context),
        stderr_to_stdout: true
      )

  defp keeper!(context) do
    port =
      Port.open({:spawn_executable, System.find_executable("perl")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [@script, "start"],
        env: for({name, value} <- environment(context), do: {~c"#{name}", ~c"#{value}"})
      ])

    {:os_pid, pid} = Port.info(port, :os_pid)

    # The keeper ends the release, and the release writes one more line to its log. The folder of the test
    # goes away after that, so the end of the keeper comes first.
    on_exit(fn ->
      System.cmd("kill", ["-TERM", "#{pid}"], stderr_to_stdout: true)

      gone = fn ->
        match?({_, 1}, System.cmd("kill", ["-0", "#{pid}"], stderr_to_stdout: true))
      end

      Enum.find(1..200, fn _ -> gone.() || Process.sleep(50) == :never end)
    end)

    {port, pid}
  end

  defp works!(context, name) do
    until(fn -> page(context) =~ "Koba #{name}" end)
  end

  defp page(context) do
    case Req.get("http://127.0.0.1:#{context.port}/", retry: false) do
      {:ok, %{body: body}} -> body
      _ -> ""
    end
  end

  defp until(function, left \\ 200) do
    cond do
      function.() -> :ok
      left == 0 -> flunk("it did not occur: #{inspect(Process.info(self(), :messages))}")
      true -> receive(do: ({:never, _} -> :ok), after: (50 -> until(function, left - 1)))
    end
  end

  # The first version works.
  defp started!(context) do
    assert {text, 0} = local(context, ["update", "v1.0.0"])
    assert text =~ "mise run local:start"
    keeper = keeper!(context)
    works!(context, context.old)
    keeper
  end

  test "K56-AC1 the check reads the running release without a build or a restart", context do
    started!(context)
    before = {log(context), File.read!(file(context, "koba.pid")), File.ls!(context.folder)}
    look!(context, context.old, %{rex: 4, flow: 2})
    assert {text, 0} = local(context, ["check"])
    assert text =~ context.old
    assert text =~ "Open runs in Rex: 4"
    assert text =~ "Durable headless runs: 2"
    assert text =~ "ends no work"
    refute text =~ "invented-secret"
    look!(context, context.old, %{})
    assert {text, 0} = local(context, ["check"])
    assert text =~ "Open runs in Rex: unknown"

    assert before ==
             {log(context), File.read!(file(context, "koba.pid")), File.ls!(context.folder)}
  end

  test "K56-AC2 a safe update refuses work at risk before and after the build", context do
    started!(context)
    risk = %{work: ["A review ends"]}
    version!(context, "2.0.0", risk)
    look!(context, context.old, risk)
    before = log(context)
    assert {text, 1} = local(context, ["check"])
    assert text =~ "A review ends"
    assert {text, 1} = local(context, ["update", "v2.0.0", "--safe"])
    assert text =~ "A review ends"
    assert before == log(context)
    assert {_, 2} = local(context, ["update", "--safe", "--yes"])
    look!(context, context.old, %{})
    assert {text, 1} = local(context, ["update", "v2.0.0", "--safe"])
    assert text =~ "A review ends"
    assert page(context) =~ context.old
    refute log(context) =~ "term "
  end

  test "K56-AC2 a safe update can switch without a question when work can continue", context do
    started!(context)
    look!(context, context.old, %{rex: 3, flow: 1})
    new = version!(context, "1.2.0", %{rex: 3, flow: 1})
    assert {text, 0} = local(context, ["update", "v1.2.0", "--safe"])
    assert text =~ "Open runs in Rex: 3"
    assert text =~ "Durable headless runs: 1"
    refute text =~ "yes or no"
    assert page(context) =~ "Koba #{new}"
  end

  test "K56-AC3 a missing, unreadable or incompatible version cannot pass", context do
    assert {_, 1} = local(context, ["check"])
    refute File.exists?(file(context, "current"))
    started!(context)
    look!(context, context.old, %{unknown: [1]})
    assert {_, 1} = local(context, ["check"])
    File.write!(file(context, "versions/#{context.old}/look"), "{}")
    assert {_, 1} = local(context, ["check"])
    assert page(context) =~ context.old
    refute log(context) =~ "term "
  end

  test "K51-AC3 the update changes to the newest release, and shows the time", context do
    started!(context)
    new = version!(context, "1.1.0")

    assert {text, 0} = local(context, ["update"])
    assert text =~ "There are no new migrations."
    assert text =~ "Agents in Rex go on"
    assert text =~ ~r/Koba #{new} works. The time without an answer was \d+\.\d seconds/
    assert page(context) =~ "Koba #{new}"
    refute log(context) =~ "pg_dump"
    refute log(context) =~ "migrate"
    # The keeper is the same, and no program has the name of the other computers in Erlang.
    assert log(context) =~ "start #{new} none 15"

    assert {text, 0} = local(context, ["status"])
    assert text =~ "Koba #{new} works"
    assert text =~ context.old
  end

  test "K51-AC5 the work that ends needs a yes", context do
    started!(context)
    new = version!(context, "1.1.0", %{work: ["example/repo#1: step 7 ends"]})

    assert {text, 1} = local(context, ["update"])
    assert text =~ "example/repo#1: step 7 ends"
    assert text =~ "Nothing changed"
    assert page(context) =~ context.old
    refute log(context) =~ "term"

    assert {_, 0} = local(context, ["update", "--yes"])
    assert page(context) =~ new
  end

  test "K51-AC2 a build that fails changes nothing", context do
    started!(context)
    version!(context, "1.1.0", %{}, false)
    assert {text, 1} = local(context, ["update", "--yes"])
    assert text =~ "the build failed"
    assert text =~ "Nothing changed"
    assert page(context) =~ context.old
    refute log(context) =~ "term"
  end

  test "K51-AC4 the backup comes after the stop and before the migration", context do
    started!(context)
    new = version!(context, "1.1.0", %{new: [7]})
    assert {text, 0} = local(context, ["update"])
    assert [_, backup] = Regex.run(~r/The backup of the database is (\S+)/, text)
    assert File.read!(backup) == "data\n"
    assert Bitwise.band(File.stat!(backup).mode, 0o777) == 0o600

    assert log(context) =~
             ~r/term #{context.old}.*pg_dump.*pg_restore --list.*migrate #{new}.*start #{new}/s
  end

  test "K51-AC4 without a backup, no migration runs, and the old one starts again", context do
    started!(context)
    version!(context, "1.1.0", %{new: [7]})
    File.write!(file(context, "no_backup"), "")
    assert {text, 1} = local(context, ["update"])
    assert text =~ "no backup, so no migration"
    works!(context, context.old)
    refute log(context) =~ "migrate"
  end

  test "K51-AC6 without a migration, the version before starts again by itself", context do
    started!(context)
    new = version!(context, "1.1.0")
    File.write!(file(context, "versions/#{new}/fails"), "")
    assert {text, 1} = local(context, ["update"])
    assert text =~ "Koba #{new} gives no good answer. Koba #{context.old} works again."
    assert page(context) =~ context.old
    assert {text, 1} = local(context, ["back", "--yes"])
    assert text =~ "no version before"
  end

  test "K51-AC6 after a migration, it stays stopped, and K51-AC7 the way back restores the data",
       context do
    started!(context)
    new = version!(context, "1.1.0", %{new: [7]})
    File.write!(file(context, "versions/#{new}/fails"), "")
    assert {text, 1} = local(context, ["update"])
    assert text =~ "its migration ran"
    assert text =~ "mise run local:back"
    assert page(context) == ""

    look!(context, context.old, %{unknown: [7]})
    assert {text, 1} = local(context, ["back"])
    assert text =~ "does not have what changed after this time"
    assert text =~ "Nothing changed"

    assert {text, 0} = local(context, ["back", "--yes"])
    assert text =~ ~r/The present data stays in the database koba_dev_before_\w+/
    assert page(context) =~ context.old

    # The present data gets a backup first, and no command removes a database with data.
    assert log(context) =~ ~r/pg_dump.*pg_dump.*createdb.*--exit-on-error.*RENAME TO/s
    refute log(context) =~ "dropdb"
  end

  test "K51-AC7 the way back stops when a headless step goes on without Koba", context do
    started!(context)
    version!(context, "1.1.0", %{new: [7]})
    assert {_, 0} = local(context, ["update"])
    look!(context, context.old, %{unknown: [7], flow: 1})
    assert {text, 1} = local(context, ["back", "--yes"])
    assert text =~ "Stop their runs first. Nothing changed."
    refute log(context) =~ "createdb"
  end

  test "K51-AC7 the way back stops when the headless steps are unknown", context do
    started!(context)
    version!(context, "1.1.0", %{new: [7]})
    assert {_, 0} = local(context, ["update"])
    look!(context, context.old, %{unknown: [7]})
    look = file(context, "versions/#{context.old}/look")

    File.write!(
      look,
      look |> File.read!() |> Jason.decode!() |> Map.delete("flow") |> Jason.encode!()
    )

    assert {text, 1} = local(context, ["back", "--yes"])
    assert text =~ "cannot count the headless steps. Nothing changed."
    refute log(context) =~ "createdb"
  end

  # The commit of a version. `v1.0.0` has a tag, and a commit of a release task has none.
  defp commit(context, name \\ "HEAD"), do: git!(context, ["rev-parse", name])

  # The script of a release task is in the checkout that has the commit.
  defp task(context, arguments) do
    script = Path.join(context.source, "scripts/local.pl")
    File.mkdir_p!(Path.dirname(script))
    File.cp!(@script, script)

    System.cmd("perl", [script | arguments], env: environment(context), stderr_to_stdout: true)
  end

  test "K86-AC6 the build of a commit that is not on the server changes nothing that works",
       context do
    started!(context)
    server = Path.join(context.root, "server")
    GitFixture.git!(context.root, ["clone", "-q", context.source, server])
    before = log(context)
    version!(context, "1.1.0", %{}, false)
    git!(context, ["tag", "-d", "v1.1.0"])
    id = commit(context)

    program!(Path.join(context.root, "bin/mise"), """
    #!/bin/sh
    echo "mise $*" >> "$KOBA_LOCAL/mise.log"
    case "$*" in *"mix release"*)
      for new; do :; done
      mkdir -p "$new/bin"; echo x > "$new/bin/koba"; chmod 755 "$new/bin/koba" ;;
    esac
    """)

    only = [{"KOBA_LOCAL_SOURCE", server}]
    script = Path.join(context.source, "scripts/local.pl")
    assert {"1.0.0\n", 0} = task(context, ["running"])

    {text, status} =
      System.cmd("perl", [script, "build", id],
        env: environment(context) ++ only,
        stderr_to_stdout: true
      )

    assert {status, text} == {0, text}
    assert text =~ "Koba 1.1.0-#{String.slice(id, 0, 7)} is ready"
    assert File.exists?(file(context, "versions/1.1.0-#{String.slice(id, 0, 7)}/bin/koba"))
    assert page(context) =~ context.old
    assert log(context) == before
  end

  test "K86-AC6 the switch uses the build, never builds, and says when it is missing", context do
    started!(context)
    assert {"1.0.0\n", 0} = task(context, ["running"])
    version!(context, "1.1.0", %{}, false)
    assert {text, 11} = task(context, ["switch", commit(context)])
    assert text =~ "There is no build of Koba 1.1.0"
    assert page(context) =~ context.old

    new = version!(context, "1.2.0", %{new: [7]})
    assert {text, 0} = task(context, ["switch", commit(context)])
    assert text =~ "Koba #{new} works"
    assert {"1.2.0\n", 0} = task(context, ["running"])
    assert {text, 0} = task(context, ["switch", commit(context)])
    assert text =~ "works already"

    # The first update made the folder with the code. The switch gets no commit into it, so it cannot build.
    wanted = commit(context)

    assert_raise MatchError, fn ->
      GitFixture.git!(file(context, "source"), ["cat-file", "-e", wanted])
    end
  end

  test "K86-AC18 the switch gives 10 while a restart would end work", context do
    started!(context)
    new = version!(context, "1.1.0", %{work: ["A review ends"]})
    assert {text, 10} = task(context, ["switch", commit(context)])
    assert text =~ "A review ends"
    # The way back would refuse this database.
    look!(context, new, %{new: [7], flow: 1})
    assert {text, 10} = task(context, ["switch", commit(context)])
    assert text =~ "1 headless steps go on"
    assert page(context) =~ context.old
    refute log(context) =~ "term "
    look!(context, new, %{flow: 1, rex: 2})
    assert {_, 0} = task(context, ["switch", commit(context)])
    assert page(context) =~ new
  end

  test "K86-AC12 the switch goes back by itself, or the way back restores the data", context do
    started!(context)
    new = version!(context, "1.1.0")
    File.write!(file(context, "versions/#{new}/fails"), "")
    assert {text, 1} = task(context, ["switch", commit(context)])
    assert text =~ "Koba #{context.old} works again."
    assert {"1.0.0\n", 0} = task(context, ["running"])

    look!(context, new, %{new: [7]})
    assert {_, 1} = task(context, ["switch", commit(context)])
    assert {_, 1} = task(context, ["running"])
    look!(context, context.old, %{unknown: [7]})
    assert {_, 0} = task(context, ["back", "--yes"])
    assert {"1.0.0\n", 0} = task(context, ["running"])
  end

  test "K86-AC12 without the terminal of Koba, the switch changes nothing", context do
    assert {_, 0} = local(context, ["update", "v1.0.0"])
    version!(context, "1.1.0")
    assert {text, 1} = task(context, ["switch", commit(context)])
    assert text =~ "mise run local:start"
    assert File.read!(file(context, "current")) == context.old <> "\n"
    assert {_, 1} = task(context, ["running"])
  end

  test "K51-AC13 the keeper starts Koba again after an error, at most 5 times", context do
    {port, _} = started!(context)
    File.write!(file(context, "versions/#{context.old}/fails"), "")
    pid = context |> file("koba.pid") |> File.read!() |> String.trim()
    {_, 0} = System.cmd("kill", ["-KILL", pid])
    assert_receive {^port, {:exit_status, 1}}, 30_000
    # One start by hand, and 5 after an error.
    assert length(Regex.scan(~r/^start /m, log(context))) == 6
  end

  test "the end of the keeper ends Koba, and a second keeper does not start", context do
    {port, pid} = started!(context)
    assert {text, 1} = local(context, ["start"])
    assert text =~ "works already"
    {_, 0} = System.cmd("kill", ["-INT", "#{pid}"])
    assert_receive {^port, {:exit_status, 0}}, 30_000
    assert page(context) == ""
    assert log(context) =~ "term #{context.old}"
  end

  test "K51-AC9 the first command makes private settings, and copies no key", context do
    File.rm!(file(context, "settings"))

    {text, 0} =
      System.cmd("perl", [@script, "update", "v1.0.0"],
        env:
          environment(context) ++
            [
              {"KOBA_OWNERS", "example"},
              {"LINEAR_API_KEY", "invented-key"},
              {"OSHABERI_API_TOKEN", "op://vault/item/field"}
            ],
        stderr_to_stdout: true
      )

    settings = File.read!(file(context, "settings"))
    assert Bitwise.band(File.stat!(file(context, "settings")).mode, 0o777) == 0o600
    assert settings =~ "KOBA_OWNERS=example\n"
    assert settings =~ "OSHABERI_API_TOKEN=op://vault/item/field\n"
    assert settings =~ ~r/^KOBA_WORKSPACE=\/.+/m
    assert [_, secret] = Regex.run(~r/^SECRET_KEY_BASE=([0-9a-f]{96})$/m, settings)
    refute settings =~ "invented-key"
    assert text =~ "LINEAR_API_KEY"
    refute text =~ secret
    refute text =~ "invented-key"

    File.chmod!(file(context, "settings"), 0o644)
    assert {text, 1} = local(context, ["update"])
    assert text =~ "only you can use"
  end
end
