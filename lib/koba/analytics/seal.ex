defmodule Koba.Analytics.Seal do
  @moduledoc """
  A sealed export of the measurements, and its import (#148).

  A worktree or a sandbox that goes away can have its own measurements. Koba imports them before it removes
  the place. A seal is the SHA-256 digest of the facts in a fixed order, so a file that changed after the
  export does not go in. An import of the same file two times changes nothing, because each fact has its key.

  A place keeps its measurements in the folder `.koba/analytics`: a sealed export as `*.json`, or a
  DuckDB file as `*.duckdb`. A sealed file has the times, the states, the origin, the revision, the cost,
  and the count of tokens. It has no prompt, no terminal text, no key, and no path.
  """

  alias Koba.Analytics
  alias Koba.Analytics.{Collector, Store}

  @version 1
  @folder ".koba/analytics"
  # One megabyte is the limit of `mix koba.analytics import`. A file of a place can have more facts.
  @largest 20_000_000
  @pages 200
  @dates ~w(queued_at started_at finished_at observed_at)a

  @doc "The folder of the measurements in a worktree or a sandbox."
  def folder(place), do: Path.join(place, @folder)

  @doc "Makes the sealed map of these facts. A JSON encoder can write it."
  def seal(facts) when is_list(facts) do
    rows = Enum.map(facts, &row/1)
    %{"version" => @version, "count" => length(rows), "digest" => digest(rows), "facts" => rows}
  end

  @doc "Gives the facts of a sealed map, or an error when the seal is wrong."
  def open(%{"version" => @version, "digest" => digest, "facts" => rows} = sealed)
      when is_list(rows) and is_binary(digest) do
    cond do
      sealed["count"] != length(rows) -> {:error, :seal}
      not Enum.all?(rows, &is_map/1) -> {:error, :invalid}
      digest(rows) != digest -> {:error, :seal}
      true -> facts(rows)
    end
  end

  def open(_other), do: {:error, :invalid}

  @doc "Writes all facts of a scope from a DuckDB file to a sealed file that only this user can read."
  def export_file(config, scope, path) do
    with {:ok, facts} <- all(config, scope),
         :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(path, Jason.encode!(seal(facts))),
         :ok <- File.chmod(path, 0o600) do
      {:ok, length(facts)}
    else
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _ -> {:error, :unavailable}
    end
  end

  @doc "Imports a sealed file into a DuckDB file. It gives the number of its facts."
  def import_file(config, path) do
    with {:ok, %{size: size}} when size <= @largest <- File.stat(path),
         {:ok, text} <- File.read(path),
         {:ok, sealed} <- Jason.decode(text),
         {:ok, facts} <- open(sealed),
         :ok <- store(config, facts) do
      {:ok, length(facts)}
    else
      {:ok, %File.Stat{}} -> {:error, :limit}
      {:error, %Jason.DecodeError{}} -> {:error, :invalid}
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _ -> {:error, :invalid}
    end
  end

  @doc """
  Imports the measurements of a place into the file of this Koba, before the place goes away. It gives
  `{:ok, count}`, also with 0 when the place has none, or `{:error, text}`. After an error, the place must stay.
  """
  def collect(place, target \\ nil) do
    files = files(place)
    target = if files != [], do: target || target()

    cond do
      files == [] ->
        {:ok, 0}

      target == nil ->
        {:error,
         "Koba cannot import the measurements of this place now, because DuckDB does not answer. The place stays."}

      true ->
        files
        |> Enum.reduce_while({:ok, 0}, fn file, {:ok, total} ->
          case take(target, file) do
            {:ok, count} -> {:cont, {:ok, total + count}}
            {:error, reason} -> {:halt, {:error, text(file, reason)}}
          end
        end)
        |> tap(fn result -> if match?({:ok, _}, result), do: Collector.refresh() end)
    end
  end

  defp target do
    case Collector.place() do
      %{config: %{executable: "" <> _} = config} -> config
      _ -> nil
    end
  end

  @doc "The files of the measurements that a place has, in the order of their names."
  def files(place) do
    folder = folder(place)

    case File.ls(folder) do
      {:ok, names} ->
        for name <- Enum.sort(names),
            Path.extname(name) in [".json", ".duckdb"],
            path = Path.join(folder, name),
            match?({:ok, %{type: :regular}}, File.lstat(path)),
            do: path

      _ ->
        []
    end
  end

  defp take(target, file) do
    if Path.extname(file) == ".json", do: import_file(target, file), else: copy(target, file)
  end

  # A DuckDB file of a place has no seal. Koba reads it, seals what it read, and imports that.
  defp copy(target, file) do
    source = %{target | path: file}

    with :ok <- Store.prepare(source),
         {:ok, names} <- Store.workspaces(source) do
      Enum.reduce_while(names, {:ok, 0}, fn name, {:ok, total} ->
        with {:ok, facts} <- all(source, %{workspace: name}),
             {:ok, facts} <- open(seal(facts)),
             :ok <- store(target, facts) do
          {:cont, {:ok, total + length(facts)}}
        else
          error -> {:halt, error}
        end
      end)
    end
  end

  defp all(config, scope, cursor \\ nil, found \\ [], page \\ 1) do
    case Analytics.export_page(config, scope, cursor, 500) do
      {:ok, %{facts: facts, next: nil}} -> {:ok, found ++ facts}
      {:ok, %{facts: _}} when page >= @pages -> {:error, :limit}
      {:ok, %{facts: facts, next: next}} -> all(config, scope, next, found ++ facts, page + 1)
      error -> error
    end
  end

  defp store(config, facts) do
    facts
    |> Enum.chunk_every(500)
    |> Enum.reduce_while(:ok, fn batch, :ok ->
      case Analytics.import(config, batch) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp text(file, reason) do
    why =
      case reason do
        :seal -> "its seal is wrong, so the file changed after the export"
        :invalid -> "it is not a sealed export of Koba"
        :limit -> "it is too large"
        :busy -> "another program has the DuckDB file open"
        :timeout -> "DuckDB did not answer in time"
        _ -> "DuckDB could not read or write it"
      end

    "Koba did not import the measurements in #{Path.basename(file)}, because #{why}. The place stays."
  end

  # A fact as JSON has it: texts as keys, and a time as ISO 8601.
  defp row(fact) do
    {needed, optional} = Analytics.keys()

    for key <- needed ++ optional, into: %{} do
      value = fact[key]

      {Atom.to_string(key),
       if(match?(%DateTime{}, value), do: DateTime.to_iso8601(value), else: value)}
    end
  end

  @doc "Changes the rows of a JSON export to facts. A row with an unknown key is an error."
  def facts(rows) do
    {needed, optional} = Analytics.keys()
    names = Map.new(needed ++ optional, &{Atom.to_string(&1), &1})

    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, facts} ->
      with true <- is_map(row) and Enum.all?(Map.keys(row), &is_map_key(names, &1)),
           {:ok, fact} <- fact(row, names) do
        {:cont, {:ok, [fact | facts]}}
      else
        _ -> {:halt, {:error, :invalid}}
      end
    end)
    |> case do
      {:ok, facts} -> {:ok, Enum.reverse(facts)}
      error -> error
    end
  end

  defp fact(row, names) do
    Enum.reduce_while(row, {:ok, %{}}, fn {name, value}, {:ok, fact} ->
      key = Map.fetch!(names, name)

      case value(key, value) do
        {:ok, value} -> {:cont, {:ok, Map.put(fact, key, value)}}
        :error -> {:halt, :error}
      end
    end)
  end

  defp value(key, nil) when key in @dates, do: {:ok, nil}

  defp value(key, "" <> text) when key in @dates do
    case DateTime.from_iso8601(text) do
      {:ok, time, _offset} -> {:ok, time}
      _ -> :error
    end
  end

  defp value(key, _other) when key in @dates, do: :error
  defp value(_key, value), do: {:ok, value}

  # The order of the keys and of the facts is fixed, so the same facts always give the same digest.
  defp digest(rows) do
    text =
      rows
      |> Enum.map(fn row ->
        row |> Enum.sort() |> Enum.map(fn {key, value} -> [key, value] end)
      end)
      |> Enum.sort()
      |> Jason.encode!()

    Base.encode16(:crypto.hash(:sha256, text), case: :lower)
  end
end
