defmodule Koba.Releases.Commands do
  @moduledoc """
  The commands of a repository for a release, from `.koba/release.md` on the default branch of the server, as the
  clone on this computer knows it. See decisions 9 and 23 of `docs/specs/k86-release-in-the-queue.md`.
  """

  alias Koba.{Command, Instructions, Work, Workspace}

  @path ".koba/release.md"
  @names ~w(Version Check Build Update Running Back Users)
  @local ~w(build running back)

  @doc "The commands by their small names, or why a release is not possible."
  def read(repository) do
    with {:ok, folder, ref} <- branch(repository), do: read(folder, ref)
  end

  @doc "The same for a commit of a clone."
  def read(folder, commit) do
    case file(folder, commit, @path) do
      {:ok, text} ->
        parse(text)

      :missing ->
        {:error,
         "The default branch of the server has no file #{@path}. It needs the lines `Version:` and `Check:`"}
    end
  end

  @doc "The folder of the clone, and the default branch of the server in it."
  def branch(repository) do
    with {:ok, folder} <- Work.folder(repository),
         do: {:ok, folder, "refs/remotes/origin/#{Workspace.default_branch(repository, folder)}"}
  end

  def parse(text) do
    text
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.reduce_while({:ok, %{}}, fn line, {:ok, found} ->
      case line(line, found) do
        {:error, text} -> {:halt, wrong(text)}
        found -> {:cont, {:ok, found}}
      end
    end)
    |> complete()
  end

  defp line(line, found) do
    with [name, value] <- String.split(line, ":", parts: 2),
         true <- name in @names do
      add(name, String.trim(value), found)
    else
      _ -> {:error, "does not know the line `#{String.slice(line, 0, 100)}`"}
    end
  end

  defp add(name, "", _found), do: {:error, "has nothing after `#{name}:`"}

  defp add("Version", file, found) do
    if Path.type(file) == :absolute or ".." in Path.split(file),
      do: {:error, "names `#{file}`, and a file with the version must be in the repository"},
      else: Map.update(found, "version", [file], &(&1 ++ [file]))
  end

  defp add("Users", value, _found) when value != "none",
    do: {:error, "is wrong: `Users:` can only be `none`"}

  defp add(name, value, found) do
    key = String.downcase(name)

    if is_map_key(found, key),
      do: {:error, "has `#{name}:` more than one time"},
      else: Map.put(found, key, value)
  end

  defp complete({:ok, found}) do
    cond do
      found["version"] == nil ->
        wrong("has no line `Version:`")

      found["check"] == nil ->
        wrong("has no line `Check:`")

      found["update"] && Enum.any?(@local, &(found[&1] == nil)) ->
        wrong("has `Update:`, so it also needs `Build:`, `Running:` and `Back:`")

      true ->
        {:ok, found}
    end
  end

  defp complete(error), do: error
  defp wrong(text), do: {:error, "The file #{@path} #{text}"}

  @doc "`:ok` when Koba can release this repository without a question, or the reason that refuses it."
  def automatic(repository) do
    with {:ok, folder, ref} <- branch(repository),
         {:ok, commands} <- read(folder, ref),
         true <-
           commands["users"] == "none" ||
             {:error, "The file #{@path} does not say `Users: none`"},
         {:ok, %{note: nil} = instructions} <- Instructions.read(repository),
         :ok <- alone(instructions),
         do: route(folder, ref)
  end

  defp alone(%{parent: parent, children: children}) do
    steps = Enum.flat_map(List.wrap(parent) ++ children, &Map.keys(&1.steps))

    cond do
      17 in steps -> {:error, "This repository has a deployment, in a file for step 17"}
      18 in steps -> {:error, "This repository needs an approval, in a file for step 18"}
      true -> :ok
    end
  end

  # The same rule as `route` in `priv/work/action.sh`: each other value and a broken file ask for an approval.
  defp route(folder, ref) do
    with {:ok, text} <- file(folder, ref, ".nakama/delivery.json"),
         false <- match?({:ok, %{"mode" => mode}} when mode in ~w(solo agent), Jason.decode(text)) do
      {:error, "The file .nakama/delivery.json asks for an approval"}
    else
      _ -> :ok
    end
  end

  @doc "If the changelog of this commit has a line that is in no version."
  def unreleased?(folder, commit) do
    with {:ok, text} <- file(folder, commit, "CHANGELOG.md"),
         [_, rest] <- String.split(text, ~r/^## \[?unreleased\]?.*$/im, parts: 2) do
      rest |> String.split(~r/^## /m, parts: 2) |> hd() |> String.match?(~r/^\s*[-*]\s+\S/m)
    else
      _ -> false
    end
  end

  @doc "The commit of a name in a clone, or nil."
  def commit(folder, ref) do
    case git(folder, ["rev-parse", "--verify", "--quiet", ref <> "^{commit}"]) do
      {text, 0} -> String.trim(text)
      _ -> nil
    end
  end

  @doc "If the second commit has the first one. A commit that the clone does not know is in nothing."
  def has?(folder, commit, in_commit),
    do: match?({_, 0}, git(folder, ["merge-base", "--is-ancestor", commit, in_commit]))

  @doc "Reads the default branch of the server into the clone."
  def fetch(folder, "refs/remotes/origin/" <> branch = ref) do
    options = [
      timeout: 120,
      env: Work.environment() ++ [{"GIT_TERMINAL_PROMPT", "0"}, {"SSH_ASKPASS_REQUIRE", "never"}]
    ]

    words = ["fetch", "-q", "origin", "+refs/heads/#{branch}:#{ref}"]

    case Command.run(["git", "-C", folder | words], options) do
      {_, 0} -> :ok
      {text, _} -> {:error, "Git could not read the server. #{Koba.Tasks.Checks.short(text)}"}
    end
  end

  defp file(folder, commit, path) do
    case git(folder, ["show", "#{commit}:#{path}"]) do
      {text, 0} -> {:ok, text}
      _ -> :missing
    end
  end

  defp git(folder, arguments),
    do: Command.run(["git", "--no-optional-locks", "-C", folder | arguments])
end
