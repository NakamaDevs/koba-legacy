defmodule Koba.Inbox do
  @moduledoc """
  A bounded local inbox of caller-authenticated source messages. See K79.

  The caller must authenticate the source and supply trusted rules. A string claimed by a message
  is not authentication. This module creates no tracker ticket and sends no message.
  """
  import Bitwise
  alias Koba.Workspaces.Registry

  @identity ~w(source sender)
  @rule ~w(source sender workspace_id repository)
  @message ~w(source_id workspace_id version repository title body)
  @entry ~w(id source source_id sender workspace_id version repository title body)
  @key ~r/\A[A-Za-z0-9][A-Za-z0-9_.:-]{0,159}\z/
  @sha ~r/\A[0-9a-f]{64}\z/
  @max_bytes 1_000_000

  def empty, do: %{"schema_version" => 1, "entries" => []}

  @doc "Check a source rule and add one typed message. The draft cannot execute."
  def ingest(state, registry, rules, identity, message) do
    with true <-
           valid_state?(state) and valid_rules?(rules) and valid_identity?(identity) and
             valid_message?(message),
         true <- authorized?(rules, identity, message) || {:error, :unauthorized},
         {:ok, snapshot} <- Registry.pin(registry, message["workspace_id"]),
         true <- snapshot.version == message["version"] || {:error, :stale},
         {:ok, workspace} <- Registry.revision(registry, message["workspace_id"]),
         true <-
           (workspace.role in ~w(owner editor) and "work" in snapshot.policy["allowed_actions"]) ||
             {:error, :unauthorized},
         %{"repository" => repository} <-
           Enum.find(
             snapshot.repositories,
             &(String.downcase(&1["repository"]) == String.downcase(message["repository"]))
           ) do
      entry =
        Map.merge(message, identity)
        |> Map.put("repository", repository)
        |> Map.put("id", key(identity["source"], message["source_id"]))

      entries = state["entries"]

      case Enum.find(entries, &(&1["id"] == entry["id"])) do
        ^entry ->
          {:ok, state, result(entry, "duplicate")}

        nil when length(entries) < 1_000 ->
          changed = Map.update!(state, "entries", &(&1 ++ [entry]))

          if byte_size(Jason.encode!(changed)) <= @max_bytes,
            do: {:ok, changed, result(entry, "added")},
            else: {:error, :limit}

        nil ->
          {:error, :limit}

        _ ->
          {:error, :conflict}
      end
    else
      {:error, reason} -> {:error, reason}
      nil -> {:error, :unauthorized}
      _ -> {:error, :invalid}
    end
  end

  @doc "Read a saved entry only after checking the current source rule and workspace version again."
  def preview(state, registry, rules, identity, entry_id) do
    with true <- valid_state?(state) and is_binary(entry_id),
         %{} = entry <- Enum.find(state["entries"], &(&1["id"] == entry_id)),
         message = Map.take(entry, @message),
         {:ok, _, result} <- ingest(empty(), registry, rules, identity, message),
         true <- entry["source"] == identity["source"] and entry["sender"] == identity["sender"] do
      {:ok, %{result | disposition: "existing"}}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  @doc "Route a saved entry once to the local, non-executable backlog."
  def route(state, registry, rules, identity, entry_id) do
    with {:ok, preview} <- preview(state, registry, rules, identity, entry_id),
         true <- unambiguous?(rules, identity, preview.repository) || {:error, :ambiguous},
         backlog = Map.get(state, "backlog", []),
         true <- entry_id not in backlog || {:error, :duplicate},
         changed =
           state |> Map.put("schema_version", 2) |> Map.put("backlog", backlog ++ [entry_id]),
         true <- byte_size(Jason.encode!(changed)) <= @max_bytes || {:error, :limit} do
      {:ok, changed, %{preview | disposition: "routed"}}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid}
    end
  end

  @doc """
  Route a saved entry under the same lock as inbox writes. Give the path of the registry, and not a copy
  that can be old: then this function reads the workspace again before the write.
  """
  def route_file(path, registry, rules, identity, entry_id) when is_binary(path) do
    with_lock(path, fn ->
      with {:ok, state} <- load(path),
           {:ok, registry} <- current(registry),
           {:ok, changed, result} <- route(state, registry, rules, identity, entry_id),
           :ok <- save(path, changed),
           do: {:ok, result}
    end)
  end

  def route_file(_, _, _, _, _), do: {:error, :invalid}

  defp unambiguous?(rules, identity, repository) do
    rules
    |> Enum.filter(fn rule ->
      rule["source"] == identity["source"] and rule["sender"] == identity["sender"] and
        String.downcase(rule["repository"]) == String.downcase(repository)
    end)
    |> Enum.map(& &1["workspace_id"])
    |> Enum.uniq()
    |> length() == 1
  end

  @doc "Read an explicit local inbox file."
  def load(path) when is_binary(path) do
    with true <- Path.type(path) == :absolute,
         {:ok, %{type: :regular, size: size}} when size <= @max_bytes <- File.lstat(path),
         {:ok, text} <- File.read(path),
         {:ok, state} <- Jason.decode(text),
         true <- valid_state?(state),
         do: {:ok, state},
         else: (
           {:error, :enoent} -> {:error, :not_found}
           _ -> {:error, :invalid}
         )
  end

  def load(_), do: {:error, :invalid}

  @doc """
  Add one message to a private local file with an exclusive lock and atomic replacement.
  The registry can be a path, as in `route_file/5`.
  """
  def append(path, registry, rules, identity, message) when is_binary(path) do
    with_lock(path, fn ->
      saved =
        case load(path) do
          {:ok, state} -> {:ok, state}
          {:error, :not_found} -> {:ok, empty()}
          error -> error
        end

      with {:ok, state} <- saved,
           {:ok, registry} <- current(registry),
           {:ok, changed, result} <- ingest(state, registry, rules, identity, message),
           :ok <- if(changed == state, do: :ok, else: save(path, changed)),
           do: {:ok, result}
    end)
  end

  def append(_, _, _, _, _), do: {:error, :invalid}

  defp current(path) when is_binary(path), do: Registry.load(path)
  defp current(registry), do: {:ok, registry}

  defp with_lock(path, fun) do
    directory = Path.dirname(path)

    with true <- Path.type(path) == :absolute,
         {:ok, %{type: :directory, mode: mode}} <- File.lstat(directory),
         true <- (mode &&& 0o077) == 0,
         {:ok, lock} <- File.open(path <> ".lock", [:write, :exclusive]) do
      File.close(lock)

      try do
        fun.()
      after
        File.rm(path <> ".lock")
      end
    else
      {:error, :eexist} -> {:error, :busy}
      _ -> {:error, :invalid}
    end
  end

  defp save(path, state) do
    tmp =
      Path.join(
        Path.dirname(path),
        ".koba-inbox-" <> Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
      )

    try do
      with :ok <- File.write(tmp, Jason.encode!(state) <> "\n", [:exclusive]),
           :ok <- File.chmod(tmp, 0o600),
           do: File.rename(tmp, path)
    after
      File.rm(tmp)
    end
  end

  defp result(entry, disposition),
    do: %{
      entry_id: entry["id"],
      disposition: disposition,
      workspace_id: entry["workspace_id"],
      version: entry["version"],
      repository: entry["repository"],
      draft: %{title: entry["title"], body: entry["body"]},
      authentication: "caller_asserted",
      executable: false
    }

  defp authorized?(rules, identity, message) do
    Enum.any?(rules, fn rule ->
      rule["source"] == identity["source"] and rule["sender"] == identity["sender"] and
        rule["workspace_id"] == message["workspace_id"] and
        String.downcase(rule["repository"]) == String.downcase(message["repository"])
    end)
  end

  defp valid_identity?(value),
    do: exact?(value, @identity) and Enum.all?(@identity, &key?(value[&1]))

  defp valid_rules?(rules),
    do:
      is_list(rules) and length(rules) <= 100 and
        Enum.all?(
          rules,
          &(exact?(&1, @rule) and Enum.all?(@rule, fn field -> text?(&1[field], 160) end))
        )

  defp valid_message?(value),
    do:
      exact?(value, @message) and key?(value["source_id"]) and key?(value["workspace_id"]) and
        is_binary(value["version"]) and value["version"] =~ @sha and
        text?(value["repository"], 160) and text?(value["title"], 200) and
        text?(value["body"], 8_000)

  defp valid_state?(%{"schema_version" => 1, "entries" => entries} = state)
       when is_list(entries) and length(entries) <= 1_000 do
    map_size(state) == 2 and Enum.all?(entries, &valid_entry?/1) and
      length(Enum.uniq_by(entries, & &1["id"])) == length(entries)
  end

  defp valid_state?(%{"schema_version" => 2, "entries" => entries, "backlog" => backlog} = state)
       when is_list(entries) and is_list(backlog) do
    map_size(state) == 3 and valid_state?(%{"schema_version" => 1, "entries" => entries}) and
      length(backlog) <= length(entries) and Enum.all?(backlog, &is_binary/1) and
      length(Enum.uniq(backlog)) == length(backlog) and
      Enum.all?(backlog, fn id -> Enum.any?(entries, &(&1["id"] == id)) end)
  end

  defp valid_state?(_), do: false

  defp valid_entry?(entry),
    do:
      exact?(entry, @entry) and valid_identity?(Map.take(entry, @identity)) and
        valid_message?(Map.take(entry, @message)) and
        entry["id"] == key(entry["source"], entry["source_id"])

  defp exact?(map, keys),
    do: is_map(map) and not is_struct(map) and Enum.sort(Map.keys(map)) == Enum.sort(keys)

  defp key?(value), do: is_binary(value) and value =~ @key

  defp text?(value, max),
    do:
      is_binary(value) and String.valid?(value) and byte_size(value) in 1..max and
        not String.contains?(value, <<0>>)

  defp key(source, id),
    do: :crypto.hash(:sha256, Jason.encode!([source, id])) |> Base.encode16(case: :lower)
end
