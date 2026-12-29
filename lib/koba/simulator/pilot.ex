defmodule Koba.Simulator.Pilot do
  @moduledoc """
  Makes the folder of a local pilot: a home folder, a Git server and a clone for each repository of the seed,
  and the `koba.json` of the workspace. `priv/simulator/pilot.exs` calls it before Koba starts. A second call
  changes nothing that is there. See `docs/local.md`.

      ROOT/home                    the home folder of the pilot, with `.koba` and the trust of Claude Code
      ROOT/remotes/OWNER/NAME.git  the server of a repository: push, tag and release go here
      ROOT/workspace/NAME          its clone, where an agent gets a worktree
      ROOT/koba.json               the file of the workspace
  """

  alias Koba.Simulator.World

  @identity ~w(-c user.name=Pilot -c user.email=pilot@example.test -c commit.gpgsign=false
    -c init.defaultBranch=main -c core.hooksPath=/dev/null)

  @doc "Makes what is missing, and gives the paths."
  def prepare(root) do
    root = Path.expand(root)
    seed = World.seed()
    paths = paths(root)
    for folder <- [paths.home, paths.remotes, paths.workspace], do: File.mkdir_p!(folder)
    File.mkdir_p!(Path.join(paths.home, ".koba"))

    trust = %{projects: %{paths.workspace => %{hasTrustDialogAccepted: true}}}
    write_new(Path.join(paths.home, ".claude.json"), Jason.encode!(trust))

    # Git of the pilot never asks GitHub: each address of GitHub is the Git server of the pilot.
    write_new(Path.join(paths.home, ".gitconfig"), """
    [user]
    \tname = Pilot
    \temail = pilot@example.test
    [commit]
    \tgpgsign = false
    [tag]
    \tgpgsign = false
    [init]
    \tdefaultBranch = main
    [url "#{paths.remotes}/"]
    \tinsteadOf = https://github.com/
    \tinsteadOf = git@github.com:
    \tinsteadOf = ssh://git@github.com/
    """)

    for repository <- seed["github"]["repositories"], do: repository!(paths, repository)
    File.write!(paths.config, Jason.encode!(config(seed), pretty: true))
    paths
  end

  def paths(root) do
    %{
      root: root,
      home: Path.join(root, "home"),
      remotes: Path.join(root, "remotes"),
      workspace: Path.join(root, "workspace"),
      config: Path.join(root, "koba.json")
    }
  end

  @doc "The `koba.json` of the pilot, from the seed."
  def config(seed) do
    linear = seed["linear"] || %{}
    discord = seed["discord"]
    names = for repository <- seed["github"]["repositories"], do: repository["name"]

    repositories =
      for name <- names do
        short = short(name)

        projects =
          for project <- linear["projects"] || [],
              World.slug(project["name"]) =~ short,
              project["status"] != "backlog",
              do: %{"id" => project["id"], "name" => project["name"]}

        %{
          "repository" => name,
          "path" => short,
          "default_branch" => "main",
          "github_issues" => projects == [],
          "linear_projects" => projects
        }
      end

    %{
      "schema_version" => 1,
      "github_owners" => names |> Enum.map(&hd(String.split(&1, "/"))) |> Enum.uniq(),
      "linear" => %{
        "workspace" => linear["workspace"],
        "teams" => for(team <- linear["teams"] || [], do: team["key"])
      },
      "trusted" => seed["trusted"] || %{},
      # Koba needs an https address here. `Koba.Outside` replaces it with the simulator.
      "discord" =>
        discord &&
          Map.merge(
            %{"url" => "https://simulator.invalid"},
            Map.take(discord, ~w(guild feed threads owner))
          ),
      "repositories" => repositories
    }
    |> Map.reject(fn {_, value} -> value == nil end)
  end

  defp short(name), do: name |> String.split("/") |> List.last()

  defp repository!(paths, repository) do
    name = repository["name"]
    remote = Path.join(paths.remotes, name <> ".git")
    clone = Path.join(paths.workspace, short(name))

    unless File.dir?(remote) do
      File.mkdir_p!(Path.dirname(remote))
      git!(paths.root, ["init", "-q", "--bare", "-b", "main", remote])
    end

    unless File.dir?(clone) do
      git!(paths.root, ["init", "-q", "-b", "main", clone])

      for {key, value} <- [
            {"user.name", "Pilot"},
            {"user.email", "pilot@example.test"},
            {"commit.gpgsign", "false"},
            {"tag.gpgsign", "false"},
            {"core.hooksPath", "/dev/null"}
          ],
          do: git!(clone, ["config", key, value])

      # The clone has the address of GitHub, so Koba knows its name. Git changes it to the server of the pilot.
      git!(clone, ["config", "url.#{paths.remotes}/.insteadOf", "https://github.com/"])
      git!(clone, ["remote", "add", "origin", "https://github.com/#{name}.git"])

      for {path, text} <- files(repository) do
        file = Path.join(clone, path)
        File.mkdir_p!(Path.dirname(file))
        File.write!(file, text)
      end

      git!(clone, ["add", "-A"])
      git!(clone, ["commit", "-q", "-m", "chore: start the synthetic repository"])
      for tag <- repository["tags"] || [], do: git!(clone, ["tag", tag])
      git!(clone, ["push", "-q", "--tags", "origin", "main"])
      git!(clone, ["fetch", "-q", "origin"])
      git!(clone, ["branch", "-q", "--set-upstream-to=origin/main", "main"])
    end

    :ok
  end

  # The files of a synthetic repository. Steps 12, 16 and 17 name the programs that only Koba starts.
  defp files(repository) do
    name = repository["name"]
    version = (List.last(repository["tags"] || []) || "v0.1.0") |> String.trim_leading("v")

    %{
      "README.md" => "# #{short(name)}\n\n#{repository["description"]}\n",
      "CHANGELOG.md" =>
        "# Changelog\n\n## [Unreleased]\n\n## [#{version}] - 2026-12-01\n\n- The first version.\n",
      "lib/app.txt" => "The code of #{short(name)}.\n",
      "mise.toml" => """
      # A synthetic repository of a local pilot of Koba. It has one check, and no tools.
      [tasks.checks]
      description = "Fail when a file in lib has the word of a defect"
      run = "sh scripts/check.sh"
      """,
      "scripts/check.sh" => """
      #!/bin/sh
      # The simulated agent writes this word one time, so that a check fails and gets a correction.
      if grep -rn BROKEN lib; then
        echo "The check failed: a file in lib has the word BROKEN." >&2
        exit 1
      fi
      echo "The check passed."
      """,
      ".koba/steps/12.md" => "Program: koba:push-main\n",
      ".koba/steps/16.md" =>
        "Program: koba:release\nMove the lines below Unreleased to the new version, and commit.\n",
      ".koba/steps/17.md" =>
        "Program: echo \"The pilot deployed $(git rev-parse --short HEAD)\"\n"
    }
  end

  defp write_new(path, text), do: unless(File.exists?(path), do: File.write!(path, text))

  defp git!(directory, arguments) do
    ceiling = directory |> Path.expand() |> Path.dirname()

    env =
      for({"GIT_" <> _ = name, _} <- System.get_env(), do: {name, nil}) ++
        [{"GIT_CEILING_DIRECTORIES", ceiling}]

    case Koba.Program.cmd("git", ["-C", directory | @identity] ++ arguments,
           env: env,
           stderr_to_stdout: true
         ) do
      {output, 0} -> String.trim(output)
      {output, status} -> raise "git #{Enum.join(arguments, " ")} ended with #{status}: #{output}"
    end
  end
end
