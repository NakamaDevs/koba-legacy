defmodule Koba.Dependabot.Update do
  @moduledoc """
  Makes one update in Koba's own copy of a repository, with the lock file, and commits it. Koba does not merge
  the branch of Dependabot: it runs the program of the ecosystem itself. An ecosystem that Koba cannot do
  gives an error with the reason, and the update stays open.
  """

  alias Koba.Command
  alias Koba.Tasks.Checks

  @git_env [
    {"GIT_CONFIG_GLOBAL", "/dev/null"},
    {"GIT_TERMINAL_PROMPT", "0"},
    {"GIT_LFS_SKIP_SMUDGE", "1"}
  ]

  # The commits stay in the copy until the delivery, so they have a fixed name and no signature.
  @identity ~w(-c user.name=Koba -c user.email=koba@localhost -c commit.gpgsign=false)

  @doc "Runs git in the copy. Hooks of the repository do not run."
  def git(folder, arguments, env \\ [], timeout \\ 300) do
    Command.run(["git", "-c", "core.hooksPath=/dev/null" | arguments],
      cd: folder,
      env: @git_env ++ env,
      timeout: timeout
    )
  end

  def head(folder) do
    case git(folder, ~w(rev-parse HEAD)) do
      {sha, 0} -> String.trim(sha)
      _ -> nil
    end
  end

  @doc "Makes the update and one commit for it. Gives `:ok` or `{:error, reason}`, and then the copy is clean."
  def apply(update, folder) do
    result =
      with :ok <- known(update),
           :ok <- change(update["ecosystem"], update, folder),
           :ok <- commit(update, folder) do
        :ok
      end

    if result != :ok, do: clean(folder)
    result
  end

  def clean(folder) do
    git(folder, ~w(reset --quiet --hard HEAD))
    git(folder, ~w(clean --quiet -d --force))
    :ok
  end

  defp known(%{"package" => nil}),
    do:
      {:error,
       "Koba cannot read one package and its versions from the title. A group stays with Dependabot"}

  defp known(update) do
    safe? = &(is_binary(&1) and &1 =~ ~r{\A[\w@][\w@./+-]*\z})

    if safe?.(update["package"]) and safe?.(update["to"]),
      do: :ok,
      else:
        {:error, "The name of the package or the version has a sign that Koba does not accept"}
  end

  defp commit(update, folder) do
    message = "build(deps): bump #{update["package"]} from #{update["from"]} to #{update["to"]}"
    git(folder, ~w(add --all))

    case git(folder, ~w(diff --cached --quiet)) do
      {_, 0} ->
        {:error, "The program changed no file. The default branch can have this version already"}

      _ ->
        case git(folder, @identity ++ ["commit", "--quiet", "-m", message]) do
          {_, 0} -> :ok
          {output, _} -> {:error, "The commit failed: " <> Checks.short(output)}
        end
    end
  end

  ## Each ecosystem

  defp change("hex", update, folder) do
    package = update["package"]
    directory = directory(update, folder)

    if Enum.any?(update["files"], &(Path.basename(&1) == "mix.exs")),
      do: mix_requirement(Path.join(directory, "mix.exs"), package, update)

    tool(folder, directory, ["mix", "deps.update", package], 600)
  end

  defp change("npm_and_yarn", update, folder) do
    directory = directory(update, folder)
    wanted = "#{update["package"]}@#{update["to"]}"
    has? = &File.exists?(Path.join(directory, &1))

    command =
      cond do
        has?.("pnpm-lock.yaml") -> ["pnpm", "add", wanted, "--lockfile-only", "--ignore-scripts"]
        has?.("yarn.lock") and has?.(".yarnrc.yml") -> ["yarn", "up", wanted]
        has?.("yarn.lock") -> ["yarn", "upgrade", wanted, "--ignore-scripts"]
        has?.("bun.lock") or has?.("bun.lockb") -> ["bun", "add", wanted, "--ignore-scripts"]
        true -> ["npm", "install", wanted, "--package-lock-only", "--ignore-scripts"]
      end

    tool(folder, directory, command, 600)
  end

  defp change("cargo", update, folder) do
    command = ["cargo", "update", "-p", update["package"], "--precise", update["to"]]
    tool(folder, directory(update, folder), command, 600)
  end

  defp change("pub", update, folder) do
    directory = directory(update, folder)

    program =
      case File.read(Path.join(directory, "pubspec.yaml")) do
        {:ok, text} -> if text =~ ~r/sdk:\s*flutter/, do: "flutter", else: "dart"
        _ -> "dart"
      end

    tool(folder, directory, [program, "pub", "upgrade", update["package"]], 600)
  end

  # Only a file with fixed versions, such as requirements.txt.
  defp change("pip", update, folder) do
    package = Regex.escape(update["package"])

    pattern =
      Regex.compile!(
        "^(#{package}(?:\\[[^\\]]*\\])?==)#{Regex.escape(update["from"])}(\\s|;|$)",
        "im"
      )

    changed =
      for path <- update["files"], Path.extname(path) == ".txt", file = inside(folder, path) do
        text = File.read!(file)
        new = Regex.replace(pattern, text, fn _, start, rest -> start <> update["to"] <> rest end)
        if new != text, do: File.write!(file, new)
        new != text
      end

    if true in changed,
      do: :ok,
      else:
        {:error, "Koba updates only a file of pip with fixed versions, such as requirements.txt"}
  end

  defp change("github_actions", update, folder) do
    package = update["package"]
    source = package |> String.split("/") |> Enum.take(2) |> Enum.join("/")

    pattern =
      Regex.compile!(
        "(uses:\\s*[\"']?#{Regex.escape(package)}@)([\\w.\\/-]+)([\"']?)([ \\t]*#[^\\n]*)?"
      )

    files =
      Path.wildcard(Path.join(folder, ".github/workflows/*.{yml,yaml}"), match_dot: true) ++
        Path.wildcard(Path.join(folder, "**/action.{yml,yaml}"), match_dot: true)

    # A file with a full commit ID keeps a full commit ID.
    needs_id? =
      Enum.any?(files, fn file ->
        Regex.scan(pattern, File.read!(file))
        |> Enum.any?(&(Enum.at(&1, 2) =~ ~r/\A[0-9a-f]{40}\z/))
      end)

    with {:ok, id} <- if(needs_id?, do: commit_id(source, update["to"]), else: {:ok, nil}) do
      for file <- Enum.uniq(files) do
        text = File.read!(file)

        new =
          Regex.replace(pattern, text, fn whole, start, ref, quote, _note ->
            cond do
              ref =~ ~r/\A[0-9a-f]{40}\z/ -> "#{start}#{id}#{quote} # v#{plain(update["to"])}"
              true -> whole |> String.replace(start <> ref, start <> reference(ref, update["to"]))
            end
          end)

        if new != text, do: File.write!(file, new)
      end

      :ok
    end
  end

  defp change(ecosystem, _update, _folder),
    do: {:error, "Koba cannot make an update of #{ecosystem || "this ecosystem"} itself yet"}

  defp plain(version), do: String.trim_leading(version, "v")

  # "v4" becomes "v5", and "v4.1.0" becomes "v5.0.2".
  defp reference(old, to) do
    prefix = if String.starts_with?(old, "v"), do: "v", else: ""
    parts = old |> plain() |> String.split(".") |> length()
    prefix <> (to |> plain() |> String.split(".") |> Enum.take(parts) |> Enum.join("."))
  end

  # The commit of the tag. An annotated tag has it in the line with "^{}".
  defp commit_id(source, version) do
    version = plain(version)

    tags =
      for name <- ["v" <> version, version],
          suffix <- ["", "^{}"],
          do: "refs/tags/#{name}#{suffix}"

    url = "https://github.com/#{source}.git"

    case Command.run(["git", "ls-remote", url | tags], env: @git_env, timeout: 60) do
      {output, 0} ->
        lines = for line <- String.split(output, "\n", trim: true), do: String.split(line, "\t")

        peeled =
          Enum.find(
            lines,
            &(match?([_, "refs/tags/" <> _], &1) and String.ends_with?(Enum.at(&1, 1), "^{}"))
          )

        case peeled || List.first(lines) do
          [<<id::binary-size(40)>>, _] -> {:ok, id}
          _ -> {:error, "Koba did not find the tag of version #{version} in #{source}"}
        end

      {output, _} ->
        {:error, "Koba could not read the tags of #{source}: " <> Checks.short(output)}
    end
  end

  defp mix_requirement(path, package, update) do
    pattern = Regex.compile!("(\\{:#{Regex.escape(package)},\\s*\")([^\"]+)(\")")

    with {:ok, text} <- File.read(path),
         [_, _, old, _] <- Regex.run(pattern, text) do
      new = update["requirement"] || bump(old, update["to"])
      changed = Regex.replace(pattern, text, fn _, a, _, c -> a <> new <> c end, global: false)
      File.write!(path, changed)
    end

    :ok
  end

  # "~> 1.2" with the version 2.0.3 becomes "~> 2.0".
  defp bump(old, to) do
    Regex.replace(
      ~r/\d+(\.\d+)*/,
      old,
      fn number, _ ->
        to |> String.split(".") |> Enum.take(length(String.split(number, "."))) |> Enum.join(".")
      end,
      global: false
    )
  end

  defp directory(update, folder), do: inside(folder, update["directory"] || ".") || folder

  # A path of a pull request cannot leave the copy.
  defp inside(folder, path) do
    full = Path.expand(path, folder)
    if full == folder or String.starts_with?(full, folder <> "/"), do: full
  end

  defp tool(folder, directory, command, timeout) do
    case Checks.mise(folder, ["mise", "exec", "--" | command], timeout, directory) do
      {_, 0} ->
        :ok

      {_, 124} ->
        {:error, "#{hd(command)} did not end in #{div(timeout, 60)} minutes"}

      {output, _} ->
        {:error, "#{Enum.join(Enum.take(command, 2), " ")} failed: " <> Checks.short(output)}
    end
  end
end
