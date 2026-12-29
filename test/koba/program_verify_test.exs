defmodule Koba.ProgramVerifyTest do
  use ExUnit.Case, async: true

  import Koba.GitFixture, only: [git!: 2]
  import Koba.ProgramFixture

  setup :context

  setup context do
    script = "scripts/verify_check.pl"
    write(context.work, script, File.read!(script))
    config = File.read!("mise.toml")

    tasks =
      config
      |> String.split(~r/(?=^\[tasks\.)/m)
      |> Enum.filter(
        &Regex.match?(
          ~r/^\[tasks\.(?:"(?:verify:(?:static|assets|test)|security:secrets|check:stories)"|verify)\]/,
          &1
        )
      )

    write(
      context.work,
      "mise.toml",
      "[tasks.\"db:start\"]\nrun = \"true\"\n" <> Enum.join(List.flatten(tasks), "\n")
    )

    write(context.work, "scripts/test_run.pl", "print qq(Test parts completed.\\n);\n")
    git!(context.work, ~w(add -A))
    git!(context.work, ~w(commit -q -m checks))

    executable = System.find_executable("mise")

    program(context.bin, "mise", """
    export MISE_OFFLINE=1 MISE_AUTO_INSTALL=false MISE_AUTO_INSTALL_DISABLE_TOOLS=1
    exec "#{executable}" "$@"
    """)

    program(context.bin, "elixir", "exit 0\n")
    program(context.bin, "gitleaks", "echo secrets >> '#{context.root}/calls'\n")

    program(context.bin, "mix", """
    echo "$1" >> '#{context.root}/calls'
    if test "$1" = format && test ! -e '#{context.root}/once'; then
      touch '#{context.root}/once'
      exit 75
    fi
    """)

    :ok
  end

  # Mise stops before each task when MISE_JOBS is there without a value.
  test "K23-AC61 a check gets no empty setting", context do
    names = ~w(MISE_JOBS KOBA_VERIFY_RESULTS KOBA_VERIFY_REVISION)

    program(
      context.bin,
      "settings",
      "env | grep -E '^(#{Enum.join(names, "|")})=$' && exit 1\nexit 0\n"
    )

    assert %{"status" => 0} = run(context, "settings")
    assert %{"status" => 0} = run(context, "mise run check:stories")
  end

  test "K23-AC61 the full Mise graph records independent results and retries one temporary failure",
       context do
    result = run(context, "mise run verify")
    assert result["status"] == 0
    assert result["clean"]
    assert result["commit"] == head(context)
    checks = hd(result["programs"])["checks"]

    assert Enum.map(checks, &{&1["name"], &1["attempt"], &1["status"]}) == [
             {"check:stories", 1, 0},
             {"security:secrets", 1, 0},
             {"verify:assets", 1, 0},
             {"verify:static", 1, 75},
             {"verify:static", 2, 0},
             {"verify:test", 1, 0}
           ]

    assert Enum.all?(checks, &(&1["commit"] == result["commit"]))

    assert Enum.count(
             File.read!(Path.join(context.root, "calls")) |> String.split(),
             &(&1 == "secrets")
           ) == 1

    assert Enum.any?(
             result["handoff"]["evidence"],
             &String.contains?(&1["text"] || "", "attempt 2")
           )
  end

  test "a dirty tree, a new file or a permanent failure prevents any retry", context do
    for {body, status} <- [{"touch unexpected", 75}, {"true", 1}] do
      program(context.bin, "mix", """
      echo "$1" >> '#{context.root}/calls'
      #{body}
      exit #{status}
      """)

      result = run(context, "mise run verify")
      assert result["status"] != 0
      checks = hd(result["programs"])["checks"]
      assert Enum.count(checks, &(&1["name"] == "verify:static")) == 1
      refute Enum.any?(checks, &(&1["name"] == "verify:test"))
    end
  end

  test "a second temporary failure ends the step", context do
    program(context.bin, "mix", "exit 75\n")
    result = run(context, "mise run verify")
    assert result["status"] != 0

    assert Enum.map(
             Enum.filter(hd(result["programs"])["checks"], &(&1["name"] == "verify:static")),
             & &1["status"]
           ) == [75, 75]
  end

  test "the full command owns the result and only a clean step 9 can retry", context do
    program(context.bin, "mix", "exit 75\n")
    write(context.work, "untracked.txt", "New input.\n")
    result = run(context, "mise run verify")
    refute result["clean"]
    assert result["status"] != 0
    checks = hd(result["programs"])["checks"]
    assert Enum.count(checks, &(&1["name"] == "verify:static")) == 1
    assert Enum.all?(checks, &(&1["commit"] == ""))

    File.rm!(Path.join(context.work, "untracked.txt"))
    result = run(context, "mise run verify", %{step: 14})
    assert result["status"] != 0
    refute hd(result["programs"])["checks"]
  end

  defp calls(context) do
    case File.read(Path.join(context.root, "calls")) do
      {:ok, text} -> String.split(text)
      _ -> []
    end
  end

  test "K89-AC9 a check that passed for the same files does not run again, and other files run all checks",
       context do
    assert %{"status" => 0} = run(context, "mise run verify")
    first = calls(context)
    assert "format" in first and "compile" in first

    File.rm!(Path.join(context.root, "calls"))
    result = run(context, "mise run verify")
    assert result["status"] == 0
    # The scan for secrets reads the history, so it always runs.
    assert calls(context) == ["secrets"]

    assert result["shown"] =~
             "verify:test passed for these files before, so it does not run again. Tree: "

    checks = hd(result["programs"])["checks"]

    assert Enum.map(checks, &{&1["name"], &1["attempt"], &1["status"]}) == [
             {"check:stories", 1, 0},
             {"security:secrets", 1, 0},
             {"verify:assets", 1, 0},
             {"verify:static", 1, 0},
             {"verify:test", 1, 0}
           ]

    assert Enum.all?(checks, &(&1["commit"] == head(context)))

    # A new file is not in the tree of the commit, so Git does not confirm the content.
    File.rm!(Path.join(context.root, "calls"))
    write(context.work, "untracked.txt", "New input.\n")
    run(context, "mise run verify")
    assert "format" in calls(context)

    # Another commit has another tree.
    File.rm!(Path.join(context.root, "calls"))
    commit(context.work, "untracked.txt", "Now in a commit.\n")
    assert %{"status" => 0} = run(context, "mise run verify")
    assert "format" in calls(context) and "compile" in calls(context)
  end

  test "K89-AC9 a measurement runs each check again" do
    assert File.read!("scripts/measure.pl") =~ "$ENV{KOBA_VERIFY_FRESH} = 1;"
    assert File.read!("scripts/verify_check.pl") =~ "!$ENV{KOBA_VERIFY_FRESH} ? clean_tree() : ''"
  end

  test "K89-AC12 a check that is not green writes no record, and it runs again", context do
    program(context.bin, "mix", """
    echo "$1" >> '#{context.root}/calls'
    exit 1
    """)

    assert run(context, "mise run verify")["status"] != 0
    File.rm!(Path.join(context.root, "calls"))
    result = run(context, "mise run verify")
    assert result["status"] != 0
    assert "format" in calls(context)
    refute result["shown"] =~ "verify:static passed for these files before"

    records = Path.wildcard(Path.join(context.root, "cache/koba/verified/*-verify-static.json"))
    assert records == []
  end

  test "a security check is never retried", context do
    program(context.bin, "gitleaks", "echo secrets >> '#{context.root}/calls'\nexit 75\n")
    result = run(context, "mise run verify")
    assert result["status"] != 0
    checks = hd(result["programs"])["checks"]
    assert [%{"status" => 75}] = Enum.filter(checks, &(&1["name"] == "security:secrets"))
  end
end
