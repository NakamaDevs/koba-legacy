defmodule Koba.Connector.State do
  @moduledoc """
  Reads the state of this computer for the server, only in the folders of `connector.json`, and only
  the fields of decision 26 of `docs/specs/k34-many-computers.md`. It changes nothing.
  """

  alias Koba.Computers.Message
  alias Koba.Work.Rex
  alias Koba.Workspace.Local

  @doc "The fields of the message `state`, without the identifier."
  def all(settings, program) do
    roots = roots(settings)

    clones =
      roots
      |> Enum.flat_map(&clones/1)
      |> Task.async_stream(&read(&1, roots), max_concurrency: 4, timeout: :infinity)
      |> Enum.map(fn {:ok, clone} -> clone end)

    %{"version" => version(), "rex" => Rex.here(program), "clones" => clones}
  end

  @doc """
  One clone. The name must be one that the search in the folders finds, so another name starts no
  program.
  """
  def folder(settings, name) do
    roots = roots(settings)

    case Enum.find(Enum.flat_map(roots, &clones/1), fn {found, _path} -> found == name end) do
      nil -> {:error, "unknown_folder"}
      clone -> {:ok, read(clone, roots)}
    end
  end

  defp version, do: to_string(Application.spec(:koba, :vsn))

  defp roots(settings), do: Enum.map(settings.folders, &%{&1 | path: real(&1.path)})

  # The search follows no link below the folder. Git can also have its data in another place.
  defp clones(root) do
    for path <- Local.clones(root.path, root.skip),
        directory = if(path == ".", do: root.path, else: Path.join(root.path, path)),
        inside?(real(git_folder(directory)), root),
        name = name(root, directory),
        Message.folder?(name),
        do: {name, directory}
  end

  # In a submodule, `.git` is a file that names the folder.
  defp git_folder(directory) do
    git = Path.join(directory, ".git")

    case File.read(git) do
      {:ok, "gitdir: " <> folder} -> Path.expand(String.trim(folder), directory)
      _ -> git
    end
  end

  defp read({name, directory}, roots) do
    [main | worktrees] = worktrees(directory)

    {inside, outside} =
      worktrees
      |> Enum.map(&{place(real(&1.folder), roots), &1})
      |> Enum.split_with(&elem(&1, 0))

    # Git also knows a worktree whose folder somebody deleted.
    inside = Enum.filter(inside, fn {_name, worktree} -> File.dir?(worktree.folder) end)

    directory
    |> Local.clone()
    |> Map.merge(%{
      "folder" => name,
      "branch" => text(main.branch),
      "worktrees" => Enum.map(inside, &worktree/1),
      "worktrees_outside" => length(outside)
    })
  end

  defp worktree({name, worktree}) do
    worktree.folder
    |> Local.changes()
    |> Map.merge(%{"folder" => name, "branch" => text(worktree.branch)})
  end

  # Without an answer of Git, the clone has no branch and no worktree.
  defp worktrees(directory) do
    with [] <- Local.worktrees(directory), do: [%{folder: directory, branch: nil}]
  end

  # The name of a worktree, or nil when it is outside all folders.
  defp place(path, roots) do
    root = Enum.find(roots, &inside?(path, &1))
    name = root && name(root, path)
    if name && Message.folder?(name), do: name
  end

  defp inside?(path, root) do
    below?(path, root.path) and
      not Enum.any?(root.skip, &below?(path, Path.join(root.path, &1)))
  end

  defp below?(path, folder), do: path == folder or String.starts_with?(path, folder <> "/")

  defp name(root, path) when path == root.path, do: root.name
  defp name(root, path), do: Path.join(root.name, Path.relative_to(path, root.path))

  defp text(branch), do: branch && String.replace_invalid(branch)

  # The path without a link. A part that is missing stays as it is.
  defp real(path), do: path |> Path.expand() |> Path.split() |> real("/", 40)

  defp real([], done, _left), do: done
  # A circle of links is in no folder.
  defp real(_parts, _done, 0), do: ""
  defp real(["/" | parts], _done, left), do: real(parts, "/", left)

  defp real([part | parts], done, left) do
    path = Path.join(done, part)

    case File.read_link(path) do
      {:ok, link} -> real(Path.split(Path.expand(link, done)) ++ parts, "/", left - 1)
      {:error, _} -> real(parts, path, left)
    end
  end
end
