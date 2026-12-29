defmodule Koba.ReleaseFixture do
  @moduledoc """
  A synthetic repository for the releases of `docs/specs/k86-release-in-the-queue.md`: a server, a clone, false
  programs, and a folder in place of the local version. No test makes a real release.
  """

  import ExUnit.Callbacks
  import Koba.GitFixture, only: [git!: 2]
  import Koba.ProgramFixture, only: [program: 3, write: 3]

  @changelog """
  # Changelog

  ## [Unreleased]

  ## [0.1.0] - 2026-12-01

  ### Added

  - The first version.
  """

  @doc "A server and a clone with the version 0.1.0. The clone is in `clone`, or in a new folder."
  def repository!(root, clone \\ nil) do
    bin = Path.join(root, "bin")
    local = Path.join(root, "local")
    server = Path.join(root, "server.git")
    clone = clone || Path.join(root, "clone")
    Enum.each([bin, local], &File.mkdir_p!/1)
    git!(root, ["init", "-q", "--bare", "-b", "main", server])
    File.rm_rf!(clone)
    git!(root, ["init", "-q", "-b", "main", clone])

    for {key, value} <- [
          {"user.name", "Synthetic"},
          {"user.email", "synthetic@example.test"},
          {"commit.gpgsign", "false"},
          {"core.hooksPath", "/dev/null"}
        ],
        do: git!(clone, ["config", key, value])

    git!(clone, ["remote", "add", "origin", server])
    context = %{root: root, bin: bin, server: server, clone: clone, local: local}
    File.write!(Path.join(local, "running"), "0.1.0\n")

    push!(context, %{
      "CHANGELOG.md" => @changelog,
      "VERSION" => "0.1.0\n",
      ".koba/release.md" => commands(context)
    })

    # The release is there when a file has its name.
    program(bin, "gh", """
    echo "$*" >> "#{root}/gh.log"
    [ ! -e "#{root}/gh.fails" ] || { echo "HTTP 502"; exit 1; }
    case "$1 $2" in
      "release view") [ -e "#{root}/release.$3" ] ;;
      "release create") touch "#{root}/release.$3" ;;
    esac
    """)

    context
  end

  @doc """
  The commands. Each one writes its name and the commit to `parts.log`. The file `NAME.fails` lets it fail, and
  `NAME.hold` lets it wait. `update.waits` is a computer that cannot change its version now.
  """
  def commands(context, without \\ []) do
    [
      {"Version", "VERSION"},
      {"Check", "sh #{context.root}/part.sh check"},
      {"Build", "sh #{context.root}/part.sh build"},
      {"Update", "sh #{context.root}/part.sh update"},
      {"Running", "cat #{context.local}/running"},
      {"Back", "sh #{context.root}/part.sh back"},
      {"Users", "none"}
    ]
    |> Enum.reject(fn {name, _} -> name in without end)
    |> Enum.map_join(fn {name, text} -> "#{name}: #{text}\n" end)
    |> tap(fn _ -> File.write!(Path.join(context.root, "part.sh"), part(context)) end)
  end

  defp part(%{root: root, local: local}) do
    """
    echo "$1 $KOBA_COMMIT $KOBA_VERSION $(git rev-parse HEAD)" >> "#{root}/parts.log"
    echo "The part $1 works"
    while [ -e "#{root}/$1.hold" ]; do sleep 0.05; done
    [ ! -e "#{root}/$1.fails" ] || { echo "$1 broke"; exit 1; }
    case $1 in
      build) echo "$KOBA_VERSION" > "#{local}/built" ;;
      update)
        [ ! -e "#{root}/update.waits" ] || { echo "A review works"; exit 10; }
        [ ! -e "#{root}/update.missing" ] || { rm "#{root}/update.missing"; echo "No build"; exit 11; }
        cp "#{local}/running" "#{local}/before"
        if [ -e "#{root}/update.wrong" ]; then echo 9.9.9 > "#{local}/running"
        else cp "#{local}/built" "#{local}/running"; fi ;;
      back) cp "#{local}/before" "#{local}/running" ;;
    esac
    """
  end

  @doc "Another commit on the default branch of the server, and the clone knows it."
  def push!(context, files) do
    for {path, text} <- files, do: write(context.clone, path, text)
    git!(context.clone, ~w(add -A))
    git!(context.clone, ["commit", "-q", "-m", "Change #{Enum.join(Map.keys(files), " ")}"])
    git!(context.clone, ~w(push -q origin HEAD:main))
    git!(context.clone, ~w(fetch -q origin))
    git!(context.clone, ~w(rev-parse HEAD))
  end

  @doc "Unreleased work under this heading."
  def work!(context, heading \\ "Fixed", line \\ "A correction") do
    git!(context.clone, ~w(fetch -q origin))
    git!(context.clone, ~w(reset -q --hard origin/main))

    text =
      context.clone
      |> Path.join("CHANGELOG.md")
      |> File.read!()
      |> String.replace(
        "## [Unreleased]\n",
        "## [Unreleased]\n\n### #{heading}\n\n- #{line}.\n",
        global: false
      )

    push!(context, %{"CHANGELOG.md" => text, "code.txt" => "#{heading} #{line}"})
  end

  def server(context, arguments), do: git!(context.server, arguments)
  def tags(context), do: context |> server(~w(tag --list)) |> String.split("\n", trim: true)

  @doc "The lines of the parts: the name, `KOBA_COMMIT`, `KOBA_VERSION`, and the commit of the worktree."
  def parts(context) do
    case File.read(Path.join(context.root, "parts.log")) do
      {:ok, text} -> text |> String.split("\n", trim: true) |> Enum.map(&String.split/1)
      _ -> []
    end
  end

  def touch!(context, name), do: File.write!(Path.join(context.root, name), "")
  def rm!(context, name), do: File.rm!(Path.join(context.root, name))
  def running(context), do: context.local |> Path.join("running") |> File.read!() |> String.trim()

  @doc "Koba works with this repository, and with the false programs."
  def koba!(name \\ "example/repo") do
    root = Path.join(System.tmp_dir!(), "koba-release-#{System.unique_integer([:positive])}")
    workspace = Path.join(root, "workspace")
    home = Path.join(root, "home")
    Enum.each([workspace, home], &File.mkdir_p!/1)
    context = repository!(root, Path.join(workspace, "repo"))
    saved = for key <- [:workspace, :work_environment], do: {key, Application.get_env(:koba, key)}
    Application.put_env(:koba, :workspace, workspace)

    Application.put_env(:koba, :work_environment, [
      {"HOME", home},
      {"PATH", context.bin <> ":" <> System.get_env("PATH")},
      {"KOBA_PAUSE", "0.1"}
    ])

    on_exit(fn ->
      for {key, value} <- saved do
        if value,
          do: Application.put_env(:koba, key, value),
          else: Application.delete_env(:koba, key)
      end

      File.rm_rf(root)
    end)

    config = %{
      "schema_version" => 1,
      "repositories" => [
        %{"repository" => name, "path" => "repo", "default_branch" => "main"}
      ]
    }

    file = Path.join(root, "koba.json")
    File.write!(file, Jason.encode!(config))
    :ok = Koba.Workspace.read_config(file)
    Map.merge(context, %{home: home, repository: name})
  end
end
