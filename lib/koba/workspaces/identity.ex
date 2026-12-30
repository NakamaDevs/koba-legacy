defmodule Koba.Workspaces.Identity do
  @moduledoc """
  The workspace, its settings version and the clone that a person sees before a start. See K71.

  This check reads only metadata. It does not permit an action.
  """
  alias Koba.{Config, Workspace}
  alias Koba.Workspaces.Registry

  @unregistered "No registered workspace has this clone. Check the workspace on Repositories."
  @again "Preview the start again."
  @compared [
    {["node"], "The computer changed after the preview."},
    {["root"], "The workspace root changed after the preview."},
    {["clone", "file"], "The clone changed after the preview."},
    {["workspace_id"], "The selected workspace changed after the preview."},
    {["version"], "The workspace settings changed after the preview."}
  ]
  @keys Enum.flat_map(@compared, &elem(&1, 0))

  @doc "The identity of a clone. The keys and the values can be kept as JSON."
  def read(repository, server, root, clone) do
    node = server || "local"
    root = Path.expand(root)

    with {:ok, file} <- file(server, clone),
         {:ok, id, version} <- workspace(repository, node, root, clone) do
      {:ok,
       %{
         "workspace_id" => id,
         "version" => version,
         "node" => node,
         "root" => root,
         "clone" => clone,
         "file" => file
       }}
    end
  end

  @doc """
  The ID of the workspace of something that has no clone: a notification without a run, or a ticket before its
  first run. With a registry, `repository` selects the workspace. The answer is nil when Koba cannot tell
  which workspace it is.
  """
  def id(root, repository \\ nil) do
    root = Path.expand(root)

    case Registry.load(Registry.path(root)) do
      {:error, :not_found} -> Registry.legacy_id(root)
      {:ok, registry} -> registered_id(registry["workspaces"], repository, root)
      _ -> nil
    end
  end

  defp registered_id([workspace], nil, _root), do: workspace["id"]
  defp registered_id(_workspaces, nil, _root), do: nil

  defp registered_id(workspaces, repository, root) do
    ids =
      for workspace <- workspaces,
          %{} = data <- [workspace["versions"][workspace["current"]]],
          Enum.any?(
            data["repositories"],
            &(String.downcase(&1["repository"]) == String.downcase(repository))
          ),
          do: workspace["id"]

    case ids do
      # A repository that no workspace has is in the workspace of the root, as for a run.
      [] -> Registry.legacy_id(root)
      [id] -> id
      _ -> nil
    end
  end

  @doc "Compares the identity of the preview with the one of now, and gives the first difference."
  def compare(%{} = seen, now) do
    if Enum.all?(@keys, &Map.has_key?(seen, &1)) do
      Enum.find_value(@compared, :ok, fn {keys, reason} ->
        if Map.take(seen, keys) != Map.take(now, keys), do: {:error, "#{reason} #{@again}"}
      end)
    else
      {:error, "The preview is not complete. #{@again}"}
    end
  end

  def compare(_seen, _now), do: {:error, "The preview is not complete. #{@again}"}

  # Another folder can take the same path. Koba has no such witness on a Rex server.
  defp file(nil, clone) do
    case File.lstat(clone) do
      {:ok, %{type: :directory} = stat} -> {:ok, [stat.major_device, stat.inode]}
      _ -> {:error, "The clone is missing. Check its folder on Repositories."}
    end
  end

  defp file(_server, _clone), do: {:ok, nil}

  defp workspace(repository, node, root, clone) do
    # `Koba.Work.RexScope` reads the same file from the same root.
    case Registry.load(Registry.path(root)) do
      {:error, :not_found} -> {:ok, Registry.legacy_id(root), legacy_version(repository, clone)}
      {:ok, registry} -> registered(registry, repository, node, root, clone)
      _ -> {:error, "Koba cannot read the workspace registry. Correct its file."}
    end
  end

  defp registered(registry, repository, node, root, clone) do
    entries =
      for workspace <- registry["workspaces"],
          %{} = data <- [workspace["versions"][workspace["current"]]],
          entry <- data["repositories"],
          String.downcase(entry["repository"]) == String.downcase(repository),
          do: {workspace, data["roots"], entry}

    # The name of a repository is not sufficient, because two workspaces can have it.
    matches =
      for {workspace, roots, entry} <- entries,
          binding <- roots,
          binding["name"] == entry["root"] and binding["node"] == node,
          clone?(binding["path"], entry["path"], clone),
          do: workspace

    case {entries, matches} do
      {[], _} -> {:ok, Registry.legacy_id(root), legacy_version(repository, clone)}
      {_, [workspace]} -> {:ok, workspace["id"], workspace["current"]}
      _ -> {:error, @unregistered}
    end
  end

  defp clone?(root, nil, clone),
    do: String.starts_with?(clone, String.trim_trailing(root, "/") <> "/")

  defp clone?(root, path, clone), do: Path.join(root, path) == clone

  # The same value as in the scope of a Rex run.
  defp legacy_version(repository, clone),
    do: digest({Config.find(Workspace.config(), repository), clone})

  defp digest(value) do
    :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
    |> Base.encode16(case: :lower)
  end
end
