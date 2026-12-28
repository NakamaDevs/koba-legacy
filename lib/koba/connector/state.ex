defmodule Koba.Connector.State do
  @moduledoc """
  Reads the state of this computer for the server, only in the folders of `connector.json`, and only
  the fields of decision 26 of `docs/specs/k34-many-computers.md`. It changes nothing.
  """

  alias Koba.Computers.Message
  alias Koba.Connector.Git
  alias Koba.Work.Rex
  alias Koba.Workspace.Local

  # In milliseconds, for one command of Git and for one clone with its worktrees.
  @limits %{git: 30_000, clone: 120_000}

  @doc "The fields of the message `state`, without the identifier. `limits` is only for a test."
  def all(settings, program, limits \\ @limits) do
    roots = roots(settings)

    clones = roots |> Enum.flat_map(&clones/1) |> read_all(roots, limits)
    %{"version" => version(), "rex" => Rex.here(program), "clones" => clones}
  end

  @doc """
  One clone. The name must be one that the search in the folders finds, so another name starts no
  program.
  """
  def folder(settings, name, limits \\ @limits) do
    roots = roots(settings)

    case Enum.find(Enum.flat_map(roots, &clones/1), fn {found, _path} -> found == name end) do
      nil -> {:error, "unknown_folder"}
      clone -> {:ok, hd(read_all([clone], roots, limits))}
    end
  end

  defp version, do: to_string(Application.spec(:koba, :vsn))

  # A clone that needs too long is in the state, and nothing is known about it. The others are complete.
  defp read_all(clones, roots, limits) do
    clones
    |> Task.async_stream(&read(&1, roots, limits.git),
      max_concurrency: 4,
      timeout: limits.clone,
      on_timeout: :kill_task
    )
    |> Enum.zip_with(clones, fn
      {:ok, clone}, _found -> clone
      {:exit, :timeout}, {name, _directory} -> unknown(name)
    end)
    |> Message.acceptable()
  end

  defp unknown(name) do
    %{
      "folder" => name,
      "repository" => nil,
      "branch" => nil,
      "changes" => nil,
      "last_commit_at" => nil,
      "worktrees" => [],
      "worktrees_outside" => nil
    }
  end

  defp roots(settings) do
    for folder <- settings.folders do
      path = real(folder.path)
      %{folder | path: path, skip: Enum.map(folder.skip, &real(Path.join(path, &1)))}
    end
  end

  # The search follows no link below the folder. Git can also have its data in another place, or use the
  # data of another repository.
  defp clones(root) do
    for path <- Local.clones(root.path, Enum.map(root.skip, &Path.relative_to(&1, root.path))),
        directory = if(path == ".", do: root.path, else: Path.join(root.path, path)),
        inside?(directory, root),
        git = real(git_folder(directory)),
        inside?(git, root),
        common(git) == git,
        own_data?(git, &inside?(&1, root)),
        name = name(root, directory),
        Message.folder?(name),
        do: {name, directory}
  end

  # In a submodule and in a worktree, `.git` is a file that names the folder.
  defp git_folder(directory) do
    git = Path.join(directory, ".git")

    case Local.read_file(git) do
      {:ok, "gitdir: " <> folder} -> named(folder, directory)
      _ -> git
    end
  end

  # The folder with the branches. The Git folder of a worktree names the one of its clone.
  defp common(git) do
    case Local.read_file(Path.join(git, "commondir")) do
      {:ok, folder} -> real(named(folder, git))
      _ -> git
    end
  end

  # Git removes only the ends of lines.
  defp named(folder, from), do: folder |> String.replace(~r/[\r\n]+\z/, "") |> Path.expand(from)

  # `git-new-workdir` makes a clone whose branches are links to another one. A single branch, or a table
  # of branches, can also be such a link.
  defp own_data?(git, permitted?) do
    names = ~w(HEAD config config.worktree packed-refs refs worktrees)

    Enum.all?(names, &own?(Path.join(git, &1), permitted?)) and
      Enum.all?(~w(refs/heads reftable), &own_folder?(Path.join(git, &1), permitted?))
  end

  defp own?(path, permitted?),
    do: match?({:error, _}, File.read_link(path)) or permitted?.(real(path))

  # The folder and all below it. The search follows no link there, so it has an end.
  defp own_folder?(path, permitted?) do
    folder = real(path)
    permitted?.(folder) and own_files?(folder, permitted?)
  end

  defp own_files?(folder, permitted?) do
    case File.ls(folder) do
      {:ok, names} ->
        Enum.all?(names, fn name ->
          path = Path.join(folder, name)
          own?(path, permitted?) and (link?(path) or own_files?(path, permitted?))
        end)

      # A file, or a folder that is missing.
      {:error, _} ->
        true
    end
  end

  defp link?(path), do: match?({:ok, _}, File.read_link(path))

  # Git keeps an old entry of a worktree. Its folder can be missing, or have another repository now.
  # With tables of branches, a worktree has its own ones.
  defp worktree_of?(folder, clone, roots) do
    git = real(git_folder(folder))

    Path.dirname(git) == Path.join(clone, "worktrees") and common(git) == clone and
      own_folder?(Path.join(git, "reftable"), &permitted?(&1, roots))
  end

  defp read({name, directory}, roots, limit) do
    case Git.worktrees(directory, limit) do
      nil -> unknown(name)
      [main | worktrees] -> read(name, directory, main, worktrees, roots, limit)
    end
  end

  defp read(name, directory, main, worktrees, roots, limit) do
    # Two entries can name the same folder. Git says when the folder of an entry is gone, so the connector
    # does not look for it outside.
    {inside, outside} =
      worktrees
      |> Enum.reject(& &1.gone)
      |> Enum.map(&real(&1.folder))
      |> Enum.uniq()
      |> Enum.map(&{place(&1, roots), &1})
      |> Enum.split_with(&elem(&1, 0))

    clone = real(git_folder(directory))
    inside = Enum.filter(inside, fn {_name, path} -> worktree_of?(path, clone, roots) end)

    %{
      "folder" => name,
      "repository" => Git.repository(directory, limit),
      "branch" => main.branch,
      "changes" => changes(directory, roots, limit),
      "last_commit_at" => Git.last_commit_at(directory, ["--branches"], limit),
      "worktrees" => Enum.map(inside, &worktree(&1, roots, limit)),
      "worktrees_outside" => length(outside)
    }
  end

  # The list of Git can have the branch of an old entry, so the folder says which one it has.
  defp worktree({name, path}, roots, limit) do
    %{
      "folder" => name,
      "branch" => Git.branch(path, limit),
      "changes" => changes(path, roots, limit),
      "last_commit_at" => Git.last_commit_at(path, [], limit)
    }
  end

  # The setting `core.worktree` can name a work folder outside all folders. Nobody reads that one.
  defp changes(directory, roots, limit) do
    Git.changes(directory, &permitted?(real(&1), roots), limit)
  end

  defp permitted?(path, roots), do: Enum.any?(roots, &inside?(path, &1))

  # The name of a worktree, or nil when it is outside all folders.
  defp place(path, roots) do
    root = Enum.find(roots, &inside?(path, &1))
    root && name(root, path)
  end

  defp inside?(path, root) do
    below?(path, root.path) and
      not Enum.any?(root.skip, &below?(path, &1))
  end

  defp below?(path, folder), do: path == folder or String.starts_with?(path, folder <> "/")

  defp name(root, path) when path == root.path, do: root.name
  defp name(root, path), do: Path.join(root.name, Path.relative_to(path, root.path))

  # The path without a link, and with each name as the disk has it: on macOS, `Old` and `old` are the
  # same folder. A part that is missing stays as it is.
  defp real(path), do: path |> Path.expand() |> Path.split() |> real("/", 40)

  defp real([], done, _left), do: done
  # A circle of links is in no folder.
  defp real(_parts, _done, 0), do: ""
  defp real(["/" | parts], _done, left), do: real(parts, "/", left)

  defp real([part | parts], done, left) do
    path = Path.join(done, part)

    case File.read_link(path) do
      {:ok, link} -> real(Path.split(Path.expand(link, done)) ++ parts, "/", left - 1)
      {:error, _} -> real(parts, Path.join(done, on_disk(done, part)), left)
    end
  end

  defp on_disk(folder, part) do
    file = &File.lstat(Path.join(folder, &1))

    with {:ok, names} <- File.ls(folder),
         false <- part in names,
         {:ok, %{inode: inode, major_device: device}} <- file.(part) do
      same? = &match?({:ok, %{inode: ^inode, major_device: ^device}}, file.(&1))
      Enum.find(names, part, same?)
    else
      _ -> part
    end
  end
end
