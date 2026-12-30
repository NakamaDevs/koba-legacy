defmodule Koba.Workspaces.Registry do
  @moduledoc """
  An explicit local registry of workspace configuration snapshots. See K71.

  This registry does not select credentials or authorize execution. A caller must use the workspace
  ID and the saved version when it integrates a future execution path.
  """
  import Bitwise
  alias Koba.Config

  @max_bytes 1_000_000
  @policy_keys ~w(tracker_account allowed_actions instructions budget model rex_target)
  @empty_policy %{
    "tracker_account" => nil,
    "allowed_actions" => [],
    "instructions" => [],
    "budget" => nil,
    "model" => nil,
    "rex_target" => nil
  }
  @id ~r/\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,79}\z/
  @ticket ~r/\A[a-zA-Z0-9][a-zA-Z0-9-]{0,79}\z/

  def empty, do: %{"schema_version" => 1, "workspaces" => []}

  @doc "Preview an import without changing a registry or reading a folder."
  def preview_import(registry, legacy, root) do
    with true <- valid_registry?(registry),
         true <- valid_root?(root),
         %{"repositories" => repositories} when is_list(repositories) <- legacy do
      names = Enum.map(repositories, &if(is_map(&1), do: &1["repository"]))

      if Enum.all?(names, &is_binary/1) do
        duplicates = length(names) - length(Enum.uniq_by(names, &String.downcase/1))
        id = import_id(root)
        conflicts = conflicts(registry, id, [root])

        {:ok,
         %{
           workspace_id: id,
           repositories: length(names),
           duplicates: duplicates,
           duplicate_names: duplicate_names(names),
           root_conflicts: length(conflicts),
           conflicts: conflicts
         }}
      else
        {:error, :invalid}
      end
    else
      _ -> {:error, :invalid}
    end
  end

  @doc "Import repository settings into a stable workspace. This function writes no file."
  def import_legacy(registry, legacy, root) do
    with {:ok, preview} <- preview_import(registry, legacy, root),
         true <- preview.duplicates == 0 || {:error, :duplicates},
         true <- preview.root_conflicts == 0 || {:error, :root_conflict},
         {:ok, config} <- Config.normalize(legacy) do
      id = preview.workspace_id

      case find(registry, id) do
        nil ->
          with {:ok, registry} <- ensure_workspace(registry, id),
               {:ok, registry, _} <-
                 configure(registry, id, [root], config["repositories"], @empty_policy),
               do: {:ok, registry, id}

        _ ->
          with {:ok, snapshot} <- pin(registry, id),
               true <- root in snapshot.roots || {:error, :changed},
               do: {:ok, registry, id}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid}
    end
  end

  @doc "Create an empty workspace with an explicit stable ID and role."
  def create(registry, id, name, role) do
    cond do
      not valid_registry?(registry) or not identifier?(id) or not text?(name, 120) or
          role not in ~w(owner editor viewer) ->
        {:error, :invalid}

      length(registry["workspaces"]) >= 100 ->
        {:error, :limit}

      Enum.any?(registry["workspaces"], &(&1["id"] == id)) ->
        {:error, :exists}

      true ->
        {:ok,
         put_workspace(registry, %{
           "id" => id,
           "name" => name,
           "role" => role,
           "current" => nil,
           "versions" => %{}
         })}
    end
  end

  @doc "Save a new immutable configuration version. It never changes an earlier snapshot."
  def configure(registry, id, roots, repositories, policy) do
    with true <- valid_registry?(registry),
         %{} = workspace <- find(registry, id),
         true <- workspace["role"] in ~w(owner editor) || {:error, :forbidden},
         true <- valid_roots?(roots),
         true <- valid_policy?(policy),
         [] <- conflicts(registry, id, roots),
         {:ok, entries} <- repositories(repositories, roots) do
      data = %{"roots" => roots, "repositories" => entries, "policy" => policy}
      version = digest(data)

      if map_size(workspace["versions"]) >= 1_000 and
           not Map.has_key?(workspace["versions"], version) do
        {:error, :limit}
      else
        versions = Map.put_new(workspace["versions"], version, data)
        updated = %{workspace | "versions" => versions, "current" => version}
        {:ok, put_workspace(registry, updated), version}
      end
    else
      nil -> {:error, :not_found}
      [_ | _] -> {:error, :root_conflict}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid}
    end
  end

  @doc "Resolve a workspace ID and its current revision without exposing policy or paths."
  def revision(registry, id) do
    with true <- valid_registry?(registry),
         %{} = workspace <- find(registry, id) do
      {:ok,
       %{
         workspace_id: id,
         name: workspace["name"],
         role: workspace["role"],
         version: workspace["current"]
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "Pin the current configuration for an assignment."
  def pin(registry, id) do
    with true <- valid_registry?(registry),
         %{"current" => version} when is_binary(version) <- find(registry, id),
         do: version(registry, id, version),
         else: (_ -> {:error, :not_found})
  end

  @doc "Read one version only from its workspace."
  def version(registry, id, version) do
    with true <- valid_registry?(registry),
         %{"versions" => versions} <- find(registry, id),
         %{} = data <- versions[version] do
      {:ok,
       %{
         workspace_id: id,
         version: version,
         roots: data["roots"],
         repositories: data["repositories"],
         policy: data["policy"]
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "Resolve a ticket only through the workspace that owns the repository."
  def ticket(registry, id, repository, number) do
    with true <- is_binary(repository) and is_binary(number) and number =~ @ticket,
         {:ok, snapshot} <- pin(registry, id),
         %{"repository" => name} <-
           Enum.find(
             snapshot.repositories,
             &(String.downcase(&1["repository"]) == String.downcase(repository))
           ) do
      {:ok, %{workspace_id: id, repository: name, number: number, version: snapshot.version}}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "Read an explicit local registry file. No missing file is created."
  def load(path) when is_binary(path) do
    with true <- Path.type(path) == :absolute,
         {:ok, %{size: size, type: :regular}} when size <= @max_bytes <- File.lstat(path),
         {:ok, contents} <- File.read(path),
         {:ok, registry} <- Jason.decode(contents),
         true <- valid_registry?(registry) do
      {:ok, registry}
    else
      {:error, :enoent} -> {:error, :not_found}
      _ -> {:error, :invalid}
    end
  end

  def load(_), do: {:error, :invalid}

  @doc "Atomically replace an explicit file in a private directory."
  def save(path, registry) when is_binary(path) do
    directory = Path.dirname(path)

    with true <- Path.type(path) == :absolute and valid_registry?(registry),
         {:ok, %{type: :directory, mode: mode}} <- File.lstat(directory),
         true <- (mode &&& 0o077) == 0,
         encoded = Jason.encode!(registry),
         true <- byte_size(encoded) <= @max_bytes do
      tmp =
        Path.join(
          directory,
          ".koba-registry-" <> Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
        )

      try do
        with :ok <- File.write(tmp, encoded <> "\n", [:exclusive]),
             :ok <- File.chmod(tmp, 0o600),
             :ok <- File.rename(tmp, path),
             do: :ok
      after
        File.rm(tmp)
      end
    else
      _ -> {:error, :invalid}
    end
  end

  def save(_, _), do: {:error, :invalid}

  @doc "Use the local registry beside the workspace configuration."
  def path(root) when is_binary(root),
    do: Path.join([root, ".koba", "workspaces", "registry.json"])

  @doc "Update a registry under an exclusive local lock. The directory must already be private."
  def update(path, change) when is_binary(path) and is_function(change, 1) do
    directory = Path.dirname(path)

    with true <- Path.type(path) == :absolute,
         {:ok, %{type: :directory, mode: mode}} <- File.lstat(directory),
         true <- (mode &&& 0o077) == 0,
         {:ok, lock} <- File.open(path <> ".lock", [:write, :exclusive]) do
      File.close(lock)

      try do
        current =
          case load(path) do
            {:ok, value} -> {:ok, value}
            {:error, :not_found} -> {:ok, empty()}
            error -> error
          end

        with {:ok, registry} <- current,
             {:ok, changed, result} <- change.(registry),
             :ok <- save(path, changed),
             do: {:ok, result}
      after
        File.rm(path <> ".lock")
      end
    else
      {:error, :eexist} -> {:error, :busy}
      _ -> {:error, :invalid}
    end
  end

  @doc "Add or correct a repository against the version that the person reviewed."
  def put_repository(path, id, expected_version, entry) do
    update(path, fn registry ->
      with {:ok, snapshot} <- pin(registry, id),
           true <- snapshot.version == expected_version || {:error, :changed},
           %{"repository" => name} when is_binary(name) <- entry do
        entries =
          Enum.reject(
            snapshot.repositories,
            &(String.downcase(&1["repository"]) == String.downcase(name))
          ) ++ [entry]

        configure(registry, id, snapshot.roots, entries, snapshot.policy)
      else
        {:error, _} = error -> error
        _ -> {:error, :invalid}
      end
    end)
  end

  defp ensure_workspace(registry, id) do
    if find(registry, id),
      do: {:ok, registry},
      else: create(registry, id, "Imported workspace", "owner")
  end

  defp find(registry, id), do: Enum.find(registry["workspaces"], &(&1["id"] == id))

  defp put_workspace(registry, workspace),
    do:
      Map.update!(registry, "workspaces", fn list ->
        Enum.reject(list, &(&1["id"] == workspace["id"])) ++ [workspace]
      end)

  @doc """
  The ID of the workspace of a local root that has no registry. A run, the preview of a start and the
  import use this one value, so the import keeps the ID that the runs already have (#122).
  """
  def legacy_id(path) when is_binary(path) do
    hash = :crypto.hash(:sha256, :erlang.term_to_binary(path, [:deterministic]))
    "ws-" <> String.slice(Base.encode16(hash, case: :lower), 0, 24)
  end

  defp import_id(%{"node" => "local", "path" => path}), do: legacy_id(path)

  # A root on a different computer is a different workspace, also with the same path.
  defp import_id(root),
    do: "ws-" <> String.slice(digest(%{"node" => root["node"], "path" => root["path"]}), 0, 24)

  defp repositories(entries, roots) when is_list(entries) and length(entries) <= 2_000 do
    with true <- Enum.all?(entries, &is_map/1),
         names = Enum.map(roots, & &1["name"]),
         true <- Enum.all?(entries, &(Map.get(&1, "root", hd(names)) in names)),
         true <- Enum.all?(entries, &repository_path?(&1["path"])),
         clean = Enum.map(entries, &Map.delete(&1, "root")),
         {:ok, config} <- Config.normalize(%{"schema_version" => 1, "repositories" => clean}) do
      {:ok,
       Enum.zip_with(
         config["repositories"],
         entries,
         &Map.put(&1, "root", Map.get(&2, "root", hd(names)))
       )}
    else
      _ -> {:error, :invalid}
    end
  end

  defp repositories(_, _), do: {:error, :invalid}

  defp repository_path?(nil), do: true
  defp repository_path?("."), do: true
  defp repository_path?(path), do: relative?(path) and not String.contains?(path, "\\")

  defp valid_root?(%{"node" => node, "name" => name, "path" => path} = root) do
    map_size(root) == 3 and identifier?(node) and identifier?(name) and is_binary(path) and
      byte_size(path) in 1..1000 and Path.type(path) == :absolute and Path.expand(path) == path and
      not String.contains?(path, <<0>>)
  end

  defp valid_root?(_), do: false

  defp valid_roots?(roots) when is_list(roots) and length(roots) in 1..100 do
    Enum.all?(roots, &valid_root?/1) and
      length(Enum.uniq_by(roots, & &1["name"])) == length(roots) and
      length(Enum.uniq_by(roots, &{&1["node"], &1["path"]})) == length(roots)
  end

  defp valid_roots?(_), do: false

  defp valid_policy?(%{} = policy) do
    Enum.sort(Map.keys(policy)) == Enum.sort(@policy_keys) and
      optional_id?(policy["tracker_account"]) and optional_id?(policy["model"]) and
      optional_id?(policy["rex_target"]) and
      (is_nil(policy["budget"]) or (is_number(policy["budget"]) and policy["budget"] >= 0)) and
      is_list(policy["allowed_actions"]) and
      Enum.all?(policy["allowed_actions"], &(&1 in ~w(read work push merge release deploy))) and
      is_list(policy["instructions"]) and Enum.all?(policy["instructions"], &relative?/1)
  end

  defp valid_policy?(_), do: false
  defp optional_id?(nil), do: true
  defp optional_id?(value), do: identifier?(value)
  defp identifier?(value), do: is_binary(value) and value =~ @id

  defp text?(value, size),
    do: is_binary(value) and String.valid?(value) and byte_size(value) in 1..size

  defp relative?(path),
    do:
      is_binary(path) and byte_size(path) in 1..1000 and
        match?({:ok, _}, Path.safe_relative(path))

  defp conflicts(registry, id, roots) do
    for workspace <- registry["workspaces"],
        workspace["id"] != id,
        %{} = current <- [workspace["versions"][workspace["current"]]],
        old <- current["roots"],
        root <- roots,
        old["node"] == root["node"],
        overlap?(old["path"], root["path"]),
        uniq: true,
        do: %{workspace_id: workspace["id"], node: root["node"], root: root["name"]}
  end

  defp overlap?(a, b),
    do:
      a == b or String.starts_with?(a, String.trim_trailing(b, "/") <> "/") or
        String.starts_with?(b, String.trim_trailing(a, "/") <> "/")

  defp duplicate_names(names),
    do:
      names
      |> Enum.group_by(&String.downcase/1)
      |> Enum.filter(fn {_, values} -> length(values) > 1 end)
      |> Enum.map(fn {key, _} -> key end)
      |> Enum.sort()

  defp valid_registry?(%{"schema_version" => 1, "workspaces" => workspaces} = registry)
       when is_list(workspaces) and length(workspaces) <= 100 do
    map_size(registry) == 2 and Enum.all?(workspaces, &valid_workspace?/1) and
      length(Enum.uniq_by(workspaces, & &1["id"])) == length(workspaces) and
      Enum.all?(workspaces, fn workspace ->
        case workspace["versions"][workspace["current"]] do
          nil -> true
          snapshot -> conflicts(registry, workspace["id"], snapshot["roots"]) == []
        end
      end)
  end

  defp valid_registry?(_), do: false

  defp valid_workspace?(
         %{
           "id" => id,
           "name" => name,
           "role" => role,
           "current" => current,
           "versions" => versions
         } = workspace
       )
       when is_map(versions) do
    map_size(workspace) == 5 and identifier?(id) and text?(name, 120) and
      role in ~w(owner editor viewer) and
      (is_nil(current) or Map.has_key?(versions, current)) and map_size(versions) <= 1_000 and
      Enum.all?(versions, fn {version, data} ->
        valid_snapshot?(data) and version == digest(data)
      end)
  end

  defp valid_workspace?(_), do: false

  defp valid_snapshot?(%{"roots" => roots, "repositories" => entries, "policy" => policy} = data) do
    map_size(data) == 3 and valid_roots?(roots) and valid_policy?(policy) and
      match?({:ok, ^entries}, repositories(entries, roots))
  end

  defp valid_snapshot?(_), do: false

  defp digest(value),
    do:
      value
      |> ordered()
      |> Jason.encode!()
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)

  defp ordered(map) when is_map(map),
    do:
      map
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {key, value} -> {key, ordered(value)} end)
      |> Jason.OrderedObject.new()

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(value), do: value
end
