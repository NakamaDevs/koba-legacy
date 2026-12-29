defmodule Koba.Cleanup.Disk do
  @moduledoc """
  Reads what tickets left on this computer. It removes nothing.

  A value is nil when Git or the system gives no answer. A clean-up can use this
  data, so an error must not look like "nothing to lose".
  """

  alias Koba.Workspace.Local

  @build ~w(.dart_tool .gradle build _build deps node_modules Pods target DerivedData)

  @doc "The names of the folders that a build makes again."
  def build, do: @build

  @doc """
  Each worktree and each branch of a repository, but not the main worktree. `only` is a function
  that selects by `branch` and `folder`: then the answer has only these, which is fast enough for a check
  directly before a removal.
  """
  def items(
        directory,
        used \\ used_folders(),
        teams \\ [],
        stages \\ nil,
        pulls \\ [],
        only \\ nil
      ) do
    [main | worktrees] = worktrees(directory)
    # An integration branch can go away, so its commits are not safe there.
    stages = directory |> Local.stages(stages) |> Enum.reject(&(&1["kind"] == "shared"))
    copies = [Local.default(directory) | Enum.map(stages, & &1["name"])]
    checked_out = Enum.map([main | worktrees], & &1.branch)

    branches =
      for branch <- branches(directory),
          branch not in copies and branch not in checked_out,
          do: %{branch: branch, folder: nil, ref: branch}

    (worktrees ++ branches)
    |> Enum.filter(&(only == nil or only.(&1)))
    # Four at a time: the disk has other work to do.
    |> Task.async_stream(&item(directory, main.folder, {stages, pulls}, &1, used, teams),
      max_concurrency: 4,
      timeout: :infinity
    )
    |> Enum.map(fn {:ok, item} -> item end)
  end

  @doc "The caches from the configuration that exist, and the Docker volumes of the repositories."
  def shared(caches, repositories) do
    folders =
      for {name, path} <- caches, folder = Path.expand(path), File.dir?(folder) do
        %{"name" => name, "path" => path, "kb" => size([folder])}
      end

    folders ++ volumes(Enum.map(repositories, &(&1 |> String.split("/") |> List.last())))
  end

  defp item(directory, root, {stages, pulls}, %{folder: folder} = found, used, teams) do
    %{
      "number" => Local.number(found, teams),
      "branch" => found.branch,
      # The commit that these answers are for. A removal refuses a branch that moved after the check.
      "tip" => tip(directory, found.ref),
      "folder" => folder && Path.relative_to(folder, root),
      "commits" => Local.missing(directory, stages, found, pulls),
      "bases" => for(%{"kind" => kind, "name" => name} <- stages, kind != "production", do: name),
      "changes" => if(folder, do: changes(folder), else: 0),
      "in_use" => if(folder, do: used?(folder, used), else: false),
      "kb" => if(folder, do: size([folder]), else: 0),
      "build_kb" => if(folder, do: build_size(folder), else: 0)
    }
  end

  defp tip(directory, ref) do
    with {:ok, sha} <- git(directory, ["rev-parse", "--verify", "--quiet", ref <> "^{commit}"]),
         do: sha
  end

  @doc """
  The files of a worktree that Git ignores and that are not build output, for example a local settings
  file. A removal of the worktree removes them, and nothing can make them again. Git gives a folder as one
  line when all in it is ignored. The answer is nil when Git gives no answer.
  """
  def ignored(folder) do
    with {:ok, ^folder} <- git(folder, ~w(rev-parse --show-toplevel)),
         {:ok, text} <-
           git(folder, ~w(ls-files --others --ignored --exclude-standard --directory)) do
      text |> lines() |> Enum.reject(&build?/1) |> Enum.sort()
    else
      _ -> nil
    end
  end

  defp build?(path), do: path |> Path.split() |> Enum.any?(&(&1 in @build))

  @doc """
  The build folders of a worktree that a removal can take: Git ignores each one, and no file of Git is in
  it. A folder with the name `build` can have source files, and then it stays. The answer is nil when Git
  gives no answer.
  """
  def build_folders(folder) do
    names = @build |> Enum.flat_map(&["-o", "-name", &1]) |> tl()

    with {:ok, ^folder} <- git(folder, ~w(rev-parse --show-toplevel)),
         {text, 0} <-
           Koba.Program.cmd(
             "find",
             [folder, "-type", "d", "("] ++ names ++ ~w[) -prune -print],
             stderr_to_stdout: true
           ) do
      for path <- lines(text),
          String.starts_with?(path, folder <> "/"),
          git(folder, ["check-ignore", "--quiet", path]) != nil,
          git(folder, ["ls-files", "--", path]) == {:ok, ""},
          do: path
    else
      _ -> nil
    end
  end

  # Without a valid .git file, Git answers for the repository above the folder.
  defp changes(folder) do
    with {:ok, ^folder} <- git(folder, ~w(rev-parse --show-toplevel)),
         {:ok, text} <- git(folder, ~w(status --porcelain --untracked-files=all)) do
      length(lines(text))
    else
      _ -> nil
    end
  end

  defp used?(_folder, nil), do: nil

  defp used?(folder, used),
    do: Enum.any?(used, &(&1 == folder or String.starts_with?(&1, folder <> "/")))

  @doc "The working folder of each program of this user, or nil."
  def used_folders do
    {text, _status} = Koba.Program.cmd("lsof", ~w(-a -d cwd -Fn), stderr_to_stdout: true)
    folders = for "n" <> path <- lines(text), do: path
    if folders == [], do: nil, else: folders
  rescue
    ErlangError -> nil
  end

  defp size(folders) do
    {text, _status} = Koba.Program.cmd("du", ["-sk" | folders], stderr_to_stdout: true)
    sum(text)
  end

  defp build_size(folder) do
    names = @build |> Enum.flat_map(&["-o", "-name", &1]) |> tl()

    {text, _status} =
      Koba.Program.cmd(
        "find",
        [folder, "-type", "d", "("] ++ names ++ ~w[) -prune -exec du -sk {} +],
        stderr_to_stdout: true
      )

    sum(text)
  end

  defp sum(text) do
    for line <- lines(text), [_, kb] <- [Regex.run(~r/^(\d+)\t/, line)], reduce: 0 do
      total -> total + String.to_integer(kb)
    end
  end

  def volume_name(volume) do
    case Local.number(%{branch: volume, folder: nil}, []) do
      nil -> "Docker volume"
      number -> "Docker volume of ##{number}"
    end
  end

  defp volumes(names) do
    case Koba.Program.cmd("docker", ~w(volume ls --format {{.Name}}), stderr_to_stdout: true) do
      {text, 0} ->
        for volume <- lines(text),
            String.starts_with?(volume, Enum.flat_map(names, &[&1 <> "-", &1 <> "_"])),
            do: %{"name" => volume_name(volume), "path" => volume, "kb" => nil}

      _ ->
        []
    end
  rescue
    ErlangError -> []
  end

  defp branches(directory) do
    {:ok, text} = git(directory, ~w[for-each-ref refs/heads --format=%(refname:short)])
    lines(text)
  end

  defp worktrees(directory) do
    {:ok, text} = git(directory, ~w(worktree list --porcelain))

    for block <- String.split(text, "\n\n", trim: true) do
      field = fn name ->
        case Regex.run(~r/^#{name} (.+)$/m, block),
          do: (
            [_, value] -> value
            nil -> nil
          )
      end

      branch = field.("branch") && String.replace_prefix(field.("branch"), "refs/heads/", "")
      %{folder: field.("worktree"), branch: branch, ref: branch || field.("HEAD")}
    end
  end

  defp git(directory, arguments) do
    case Koba.Program.cmd("git", ["--no-optional-locks", "-C", directory | arguments],
           stderr_to_stdout: true
         ) do
      {text, 0} -> {:ok, String.trim_trailing(text)}
      {_error, _status} -> nil
    end
  end

  defp lines(text), do: String.split(text, "\n", trim: true)
end
