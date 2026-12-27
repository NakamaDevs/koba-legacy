defmodule Koba.GitFixture do
  @moduledoc """
  Makes real Git repositories in a temporary folder.

  Each test starts Git only with this module. Git then uses only the folder that the test names,
  and never a repository in a folder above it.
  """

  @identity ~w(-c user.name=Test -c user.email=test@example.test -c commit.gpgsign=false
    -c init.defaultBranch=main -c protocol.file.allow=always -c core.hooksPath=/dev/null)

  def git!(directory, arguments) do
    {output, 0} =
      System.cmd("git", ["-C", directory | @identity] ++ arguments,
        env: environment(directory),
        stderr_to_stdout: true
      )

    String.trim(output)
  end

  @doc "The same, and Git reads its input from a file."
  def git_input!(directory, arguments, file) do
    script = ~s(input=$1; shift; exec git "$@" < "$input")

    {output, 0} =
      System.cmd("sh", ["-c", script, "sh", file, "-C", directory | @identity] ++ arguments,
        env: environment(directory),
        stderr_to_stdout: true
      )

    String.trim(output)
  end

  @doc "False only when Git clearly says that the folder is not in a repository."
  def repository?(directory) do
    {output, status} =
      System.cmd("git", ["-C", directory, "rev-parse", "--git-dir"],
        env: Map.put(without_variables(), "LC_ALL", "C"),
        stderr_to_stdout: true
      )

    status == 0 or not String.contains?(output, "not a git repository")
  end

  def repository!(path, remote) do
    File.mkdir_p!(path)
    git!(path, ["init", "-q"])
    git!(path, ["remote", "add", "origin", remote])
    commit!(path, "first")
    path
  end

  def commit!(path, message) do
    File.write!(Path.join(path, "file.txt"), message)
    git!(path, ["add", "file.txt"])
    git!(path, ["commit", "-q", "-m", message])
  end

  # Git ignores a ceiling that is the folder itself, so the ceiling is the folder above it.
  defp environment(directory) do
    ceiling = directory |> Path.expand() |> Path.dirname()
    Map.put(without_variables(), "GIT_CEILING_DIRECTORIES", ceiling)
  end

  defp without_variables,
    do: for({"GIT_" <> _ = name, _} <- System.get_env(), into: %{}, do: {name, nil})
end
