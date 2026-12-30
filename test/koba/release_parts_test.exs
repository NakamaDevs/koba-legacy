defmodule Koba.ReleasePartsTest do
  @moduledoc "`priv/work/release.pl` of `docs/specs/k86-release-in-the-queue.md`, in a real Git repository."
  use ExUnit.Case, async: true

  import Koba.GitFixture, only: [git!: 2]
  import Koba.ReleaseFixture

  alias Koba.Releases.Commands

  setup do
    root = Path.join(System.tmp_dir!(), "koba-parts-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf(root) end)
    repository!(root)
  end

  defp input(context) do
    {:ok, commands} =
      context.clone |> git!(~w(show origin/main:.koba/release.md)) |> Commands.parse()

    %{
      "clone" => context.clone,
      "tree" => Path.join(context.root, "release/tree"),
      "main" => "main",
      "base" => git!(context.clone, ~w(rev-parse origin/main)),
      "commands" => commands
    }
  end

  # Gives the status, the result, and the output.
  defp part(context, name, input) do
    folder = Path.join(context.root, "part-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)
    for file <- ~w(release.pl action.sh), do: File.cp!("priv/work/#{file}", "#{folder}/#{file}")
    File.write!(Path.join(folder, "input.json"), Jason.encode!(input))

    {output, status} =
      Koba.Command.run(["perl", Path.join(folder, "release.pl"), name, folder],
        env: [
          {"PATH", context.bin <> ":" <> System.get_env("PATH")},
          {"KOBA_PAUSE", "0.05"}
        ]
      )

    result =
      case File.read(Path.join(folder, "result.json")) do
        {:ok, text} -> Jason.decode!(text)
        _ -> flunk("no result, status #{status}: #{output}")
      end

    {status, result, output}
  end

  # The version commit, as the input of the next parts.
  defp version!(context) do
    input = input(context)
    assert {0, result, _} = part(context, "version", input)
    Map.merge(input, Map.take(result, ~w(commit version notes)))
  end

  defp pushed!(context) do
    input = version!(context)
    assert {0, _, _} = part(context, "build", input)
    assert {0, _, _} = part(context, "push", input)
    input
  end

  test "K86-AC4 the heading gives the number, and the lines move to it", context do
    work!(context, "Fixed", "A línea ✓")
    input = version!(context)
    assert input["version"] == "0.1.1"
    assert input["notes"] == "### Fixed\n\n- A línea ✓.\n"
    show = &git!(context.clone, ["show", "#{input["commit"]}:#{&1}"])
    assert show.("VERSION") == "0.1.1"
    today = Calendar.strftime(NaiveDateTime.local_now(), "%Y-%m-%d")

    assert show.("CHANGELOG.md") == """
           # Changelog

           ## [Unreleased]

           ## [0.1.1] - #{today}

           ### Fixed

           - A línea ✓.

           ## [0.1.0] - 2026-12-01

           ### Added

           - The first version.\
           """

    assert git!(context.clone, ["log", "-1", "--format=%s", input["commit"]]) ==
             "chore: release 0.1.1"

    assert git!(context.clone, ["rev-parse", input["commit"] <> "~1"]) == input["base"]

    work!(context, "Added")
    assert %{"version" => "0.2.0"} = version!(context)
    # Before 1.0.0, a removal is not a new first number.
    work!(context, "Removed", "An old part")
    assert %{"version" => "0.2.0"} = version!(context)
  end

  test "K86-AC4 from 1.0.0 on, a removal gives a new first number, in each file", context do
    push!(context, %{
      ".koba/release.md" => "Version: mix.exs\nVersion: web/package.json\nCheck: true\n",
      "mix.exs" =>
        ~s(elixir: "~> 1.19",\n  app: :a,\n  version: "1.4.2",\n  deps: [{:a, "1.4.2"}]\n),
      "web/package.json" => ~s({"name": "a", "version": "1.4.2", "x": "1.4.2"}\n)
    })

    work!(context, "Removed", "An old part")
    input = version!(context)
    assert input["version"] == "2.0.0"
    show = &git!(context.clone, ["show", "#{input["commit"]}:#{&1}"])
    assert show.("mix.exs") =~ ~s(version: "2.0.0",\n  deps: [{:a, "1.4.2"}])
    assert show.("web/package.json") == ~s({"name": "a", "version": "2.0.0", "x": "1.4.2"})

    push!(context, %{"web/package.json" => ~s({"version": "1.4.1"})})
    assert {1, %{"text" => text}, _} = part(context, "version", input(context))
    assert text =~ "different numbers: mix.exs has 1.4.2, web/package.json has 1.4.1"
  end

  test "K86-AC5 without a line, there is no commit", context do
    assert {14, %{"text" => "Nothing to release." <> _} = result, _} =
             part(context, "version", input(context))

    refute result["commit"]
    push!(context, %{"CHANGELOG.md" => "# Changelog\n\n## [Unreleased]\n\n### Added\n"})
    assert {14, _, _} = part(context, "version", input(context))
    refute git!(context.clone, ~w(log --all --format=%s)) =~ "chore: release"
    push!(context, %{"CHANGELOG.md" => "# Changelog\n"})
    assert {1, %{"text" => text}, _} = part(context, "version", input(context))
    assert text =~ "no part `## [Unreleased]`"
  end

  test "K86-AC6 the check, the build, the tag, and the release have one commit", context do
    work!(context)
    input = version!(context)
    commit = input["commit"]
    # The clone of the owner stays as it is.
    before =
      {git!(context.clone, ~w(status --porcelain)), git!(context.clone, ~w(rev-parse HEAD))}

    for name <- ~w(check build push publish local),
        do: assert({0, _, _} = part(context, name, input))

    assert parts(context) ==
             for(name <- ~w(check build update), do: [name, commit, "0.1.1", commit])

    assert server(context, ~w(rev-parse main)) == commit
    assert server(context, ~w(rev-parse v0.1.1)) == commit
    assert File.exists?(Path.join(context.root, "release.v0.1.1"))
    assert running(context) == "0.1.1"

    assert {git!(context.clone, ~w(status --porcelain)), git!(context.clone, ~w(rev-parse HEAD))} ==
             before
  end

  test "K86-AC7 and K86-AC8 a failed check or build changes nothing outside", context do
    base = work!(context)
    input = version!(context)

    for name <- ~w(check build) do
      touch!(context, "#{name}.fails")
      assert {1, %{"text" => text}, output} = part(context, name, input)
      assert text =~ "failed with status 1. Nothing is public"
      assert output =~ "#{name} broke"
    end

    assert server(context, ~w(rev-parse main)) == base
    assert tags(context) == []
    assert running(context) == "0.1.0"
  end

  test "K86-AC7 a check that changes a file is not a check of the commit", context do
    push!(context, %{".koba/release.md" => "Version: VERSION\nCheck: echo x > VERSION\n"})
    work!(context)
    input = version!(context)
    assert {1, %{"text" => text}, _} = part(context, "check", input)
    assert text =~ "changed files of the repository"
    assert {1, %{"text" => text}, _} = part(context, "check", input)
    assert text =~ "other files than its commit"
  end

  test "K230-AC5 a release uses the named account", context do
    work!(context)
    input = pushed!(context)
    File.rename!(Path.join(context.bin, "gh"), Path.join(context.bin, "gh-answers"))

    Koba.ProgramFixture.program(context.bin, "gh", """
    [ "$*" != "auth token --user example-user" ] || { echo token-example; exit 0; }
    [ "$GH_TOKEN" = token-example ] || { echo "another account"; exit 1; }
    exec "#{context.bin}/gh-answers" "$@"
    """)

    assert {1, _, _} = part(context, "publish", input)
    input = Map.put(input, "github_account", "example-user")
    assert {0, _, output} = part(context, "publish", input)
    refute output =~ "token-example"
  end

  test "K86-AC21 a second push and a second release change nothing", context do
    work!(context)
    input = pushed!(context)
    touch!(context, "gh.fails")
    assert {1, %{"text" => text}, _} = part(context, "publish", input)
    assert text =~ "v0.1.1 are public, but GitHub did not make the release"
    rm!(context, "gh.fails")
    rm!(context, "gh.log")

    for _ <- 1..2 do
      assert {0, _, _} = part(context, "push", input)
      assert {0, _, _} = part(context, "publish", input)
    end

    log = File.read!(Path.join(context.root, "gh.log"))
    assert length(Regex.scan(~r/^release create v0\.1\.1 /m, log)) == 1
    assert tags(context) == ["v0.1.1"]

    # The worktree can be missing after the push.
    File.rm_rf!(input["tree"])
    assert {0, _, _} = part(context, "local", input)
    assert running(context) == "0.1.1"
  end

  test "K86-AC22 a push that is first leaves nothing public", context do
    work!(context)
    input = version!(context)
    other = push!(context, %{"other.txt" => "first"})
    assert {12, %{"text" => text}, _} = part(context, "push", input)
    assert text =~ "nothing is public"
    assert server(context, ~w(rev-parse main)) == other
    assert tags(context) == []
  end

  test "K86-AC22 the server takes the commit and the tag, or none of them", context do
    base = work!(context)
    input = version!(context)
    hook = Path.join(context.server, "hooks/update")

    # A rule only for tags.
    File.write!(hook, "#!/bin/sh\ncase $1 in refs/tags/*) exit 1 ;; esac\n")
    File.chmod!(hook, 0o755)
    assert {13, %{"text" => text}, _} = part(context, "push", input)
    assert text =~ "does not permit the push"
    assert server(context, ~w(rev-parse main)) == base
    assert tags(context) == []
  end

  test "a repository that asks for an approval gets no push", context do
    push!(context, %{".nakama/delivery.json" => ~s({"mode":"collaborative"})})
    base = work!(context)
    assert {13, _, output} = part(context, "push", version!(context))
    assert output =~ "asks for a pull request with an approval"
    assert server(context, ~w(rev-parse main)) == base
  end

  test "K86-AC18 the local update waits, says why, and goes on", context do
    work!(context)
    input = pushed!(context)
    touch!(context, "update.waits")
    task = Task.async(fn -> part(context, "local", input) end)

    waits = fn ->
      context.root
      |> Path.join("part-*/waits")
      |> Path.wildcard()
      |> Enum.any?(&(File.read!(&1) == "A review works" or File.read!(&1) =~ "A review works"))
    end

    Koba.AgentFixture.wait_until(waits)
    assert running(context) == "0.1.0"
    rm!(context, "update.waits")
    assert {0, _, _} = Task.await(task, 30_000)
    assert running(context) == "0.1.1"
    refute waits.()
  end

  test "K86-AC11 and K86-AC12 the wrong number goes back one time", context do
    work!(context)
    input = pushed!(context)
    touch!(context, "update.wrong")
    assert {1, %{"text" => text}, _} = part(context, "local", input)
    assert text =~ "The release v0.1.1 is public. After the local update, version 9.9.9 answered."
    assert text =~ "version 0.1.0 works"
    assert running(context) == "0.1.0"
    assert Enum.count(parts(context), &(hd(&1) == "back")) == 1

    touch!(context, "back.fails")

    assert {1, %{"text" => "The way back also failed. Version 9.9.9 works now." <> _}, _} =
             part(context, "local", input)
  end

  test "K86-AC12 an update that went back by itself needs no way back", context do
    work!(context)
    input = pushed!(context)
    touch!(context, "update.fails")
    assert {1, %{"text" => text}, _} = part(context, "local", input)
    assert text =~ "the local update failed. Version 0.1.0 works."
    refute Enum.any?(parts(context), &(hd(&1) == "back"))
    rm!(context, "update.fails")

    touch!(context, "update.missing")
    assert {15, %{"text" => text}, _} = part(context, "local", input)
    assert text =~ "Its build is missing"

    File.write!(Path.join(context.local, "running"), "")
    assert {1, %{"text" => text}, _} = part(context, "local", input)
    assert text =~ "No local version answers, so Koba changed nothing"
  end

  test "a tab shows the output until the part ends", context do
    folder = Path.join(context.root, "shown")
    File.mkdir_p!(folder)
    File.write!(Path.join(folder, "output"), "one\n")
    show = ["perl", "priv/work/release.pl", "show", folder]
    task = Task.async(fn -> Koba.Command.run(show, cd: File.cwd!()) end)
    File.write!(Path.join(folder, "output"), "two\n", [:append])
    File.write!(Path.join(folder, "status"), "0")
    assert Task.await(task, 30_000) == {"one\ntwo\n", 0}
  end
end
