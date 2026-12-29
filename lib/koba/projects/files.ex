defmodule Koba.Projects.Files do
  @moduledoc """
  Reads the files of a clone as its default branch on GitHub has them, without a checkout. Each function
  only reads. A file of the working folder that is not in a commit is not here.
  """

  alias Koba.{Command, Workspace}

  # Bytes. A lock file can be large.
  @longest 30_000_000

  @doc "The reference of the default branch, and its short commit with its date, or an error."
  def head(repository, folder) do
    ref = "refs/remotes/origin/#{Workspace.default_branch(repository, folder)}"

    case git(folder, ["log", "-1", "--format=%h %cs", ref]) do
      {text, 0} ->
        [commit, date] = String.split(text)
        {:ok, %{ref: ref, commit: commit, date: date}}

      _ ->
        {:error, "The clone has no default branch of GitHub"}
    end
  end

  @doc "The paths of all files."
  def list(folder, ref) do
    case git(folder, ["ls-tree", "-r", "--name-only", ref]) do
      {text, 0} -> {:ok, String.split(text, "\n", trim: true)}
      {text, _} -> {:error, short(text)}
    end
  end

  @doc "The text of one file, or nil."
  def read(folder, ref, path) do
    case git(folder, ["show", "#{ref}:#{path}"]) do
      {text, 0} -> text
      _ -> nil
    end
  end

  def exists?(folder, ref, path),
    do: match?({_, 0}, git(folder, ["cat-file", "-e", "#{ref}:#{path}"]))

  @doc """
  Each match of an extended pattern as `{path, match}`. Git gives only the text that matches, so a pattern
  for a name never gives the value after it.
  """
  def grep(folder, ref, pattern, paths \\ []) do
    arguments =
      ["grep", "-I", "-o", "--no-color", "-E", "-e", pattern, ref, "--"] ++
        paths ++ ~w[:(exclude)*.lock :(exclude)*-lock.* :(exclude)*.min.* :(exclude)*.svg]

    case git(folder, arguments) do
      {text, 0} ->
        prefix = ref <> ":"

        for line <- String.split(text, "\n", trim: true),
            String.starts_with?(line, prefix),
            [path, match] <- [
              line |> String.replace_prefix(prefix, "") |> String.split(":", parts: 2)
            ],
            do: {path, match}

      _ ->
        []
    end
  end

  @doc "If a path matches a pattern with `*` (in one folder) or `**` (in all folders). Without case."
  def fits?(path, pattern) do
    source =
      pattern
      |> Regex.escape()
      |> String.replace("\\*\\*/", "(?:.*/)?")
      |> String.replace("\\*\\*", ".*")
      |> String.replace("\\*", "[^/]*")

    # A pattern that ends with "/" is a folder.
    source = if String.ends_with?(pattern, "/"), do: source <> ".+", else: source
    Regex.match?(Regex.compile!("\\A" <> source <> "\\z", "i"), path)
  end

  defp git(folder, arguments) do
    Command.run(["git", "--no-optional-locks", "-C", folder | arguments],
      timeout: 120,
      longest: @longest
    )
  end

  defp short(text), do: text |> String.trim() |> String.slice(0, 300)
end
