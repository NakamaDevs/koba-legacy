defmodule Koba.History do
  @moduledoc """
  Moves the history of one Koba to another one, one time: the runs, the decisions, and the measurements. See
  issue 111. `mix koba.history` calls it. The owner starts the real move.

  `export/1` writes a file with one line of JSON for each row, and changes nothing in the database. `import/1`
  adds the rows of a file. A second import of the same file makes no copy of a row: a row with an ID that is
  the same on each computer stays one row, and Koba keeps a list of the other rows that came in. The counts
  of the two sides prove that the move is complete.

  The file has the text of the runs. It is private: keep it out of a repository.
  """

  alias Koba.Projects.Option
  alias Koba.Repo

  # In the order of the import, so that a row comes after the row that it names. `:same` means that the ID
  # is the same on each computer. `:new` means that the database gives a new ID, and `refs` names the columns
  # that have the ID of another table of this kind.
  @tables [
    %{name: "work_runs", id: :same, group: :runs, refs: %{}},
    %{name: "work_attempts", id: :same, group: :runs, refs: %{}},
    %{name: "work_questions", id: :new, group: :decisions, refs: %{}},
    %{name: "work_decisions", id: :new, group: :decisions, refs: %{}},
    %{name: "task_runs", id: :new, group: :measurements, refs: %{}},
    %{name: "task_items", id: :new, group: :measurements, refs: %{"run_id" => "task_runs"}},
    %{
      name: "task_spans",
      id: :new,
      group: :measurements,
      refs: %{"run_id" => "task_runs", "parent_id" => "task_spans"}
    }
  ]

  @page 500
  @source "history.source"

  def tables, do: Enum.map(@tables, & &1.name)

  @doc "The number of rows of each table of the history, in this database."
  def counts do
    for %{name: name} <- @tables, into: %{} do
      %{rows: [[count]]} = Repo.query!("SELECT count(*) FROM #{name}")
      {name, count}
    end
  end

  @doc "Writes the history to a file. Gives `{:ok, counts}`. The database does not change, but for the name of this history."
  def export(path) do
    source = source()

    File.open!(path, [:write, :utf8], fn file ->
      IO.write(file, Jason.encode!(%{"koba_history" => 1, "source" => source}) <> "\n")

      counts =
        for %{name: name} <- @tables, into: %{} do
          {name, export_table(file, name, 0, 0)}
        end

      {:ok, counts}
    end)
  end

  # The name of this database in the file. It stays the same, so a second export is the same history.
  defp source do
    case Option.get(@source) do
      %{"id" => id} ->
        id

      _ ->
        id = Ecto.UUID.generate()
        Option.put(@source, %{"id" => id})
        id
    end
  end

  defp export_table(file, name, offset, count) do
    %{rows: rows} =
      Repo.query!(
        "SELECT row_to_json(t)::text FROM #{name} t ORDER BY t.id LIMIT #{@page} OFFSET #{offset}",
        [],
        timeout: :infinity
      )

    for [row] <- rows, do: IO.write(file, ~s({"table":"#{name}","row":#{row}}\n))

    if length(rows) == @page,
      do: export_table(file, name, offset + @page, count + @page),
      else: count + length(rows)
  end

  @doc """
  Adds the rows of a file. Gives `{:ok, %{table => %{file: n, added: n, there: n, left_out: n}}}`. `there`
  are the rows that this database had already, and `left_out` the ones whose run is not here.
  """
  def import(path) do
    [head | lines] = path |> File.stream!() |> Enum.to_list()

    with {:ok, %{"koba_history" => 1, "source" => "" <> source}} <- Jason.decode(head) do
      rows =
        lines
        |> Enum.map(&Jason.decode!/1)
        |> Enum.group_by(& &1["table"], & &1["row"])

      Repo.transaction(
        fn ->
          for table <- @tables, into: %{} do
            columns = columns(table.name)
            results = Enum.map(rows[table.name] || [], &add(table, &1, source, columns))

            {table.name,
             %{
               file: length(results),
               added: Enum.count(results, &(&1 == :added)),
               there: Enum.count(results, &(&1 == :there)),
               left_out: Enum.count(results, &(&1 == :left_out))
             }}
          end
        end,
        timeout: :infinity
      )
    else
      _ -> {:error, "This is not a file of mix koba.history export"}
    end
  end

  defp columns(name) do
    %{rows: rows} =
      Repo.query!(
        "SELECT column_name FROM information_schema.columns WHERE table_name = $1 AND table_schema = current_schema() ORDER BY ordinal_position",
        [name]
      )

    List.flatten(rows)
  end

  # A column that only the newer Koba has keeps its default. A column that only the file has is left out.
  defp add(%{id: :same, name: name}, row, _source, columns) do
    names = Enum.filter(columns, &is_map_key(row, &1))
    insert(name, names, row, "") |> result()
  end

  defp add(%{id: :new, name: name, refs: refs}, row, source, columns) do
    old = to_string(row["id"])

    with nil <- known(source, name, old),
         {:ok, row} <- remap(row, refs, source) do
      names = Enum.filter(columns, &(is_map_key(row, &1) and &1 != "id"))

      case insert(name, names, row, " RETURNING id") do
        %{rows: [[new]]} ->
          Repo.query!(
            "INSERT INTO history_imports (source, name, old_id, new_id) VALUES ($1, $2, $3, $4)",
            [source, name, old, to_string(new)]
          )

          :added

        # Another rule of the table says that the row is there, such as the same time of a task.
        _ ->
          :there
      end
    else
      :left_out -> :left_out
      _new_id -> :there
    end
  end

  defp result(%{num_rows: 1}), do: :added
  defp result(_), do: :there

  defp insert(name, names, row, returning) do
    list = Enum.map_join(names, ", ", &~s("#{&1}"))

    Repo.query!(
      "INSERT INTO #{name} (#{list}) SELECT #{list} FROM json_populate_record(null::#{name}, $1::text::json) " <>
        "ON CONFLICT DO NOTHING#{returning}",
      [Jason.encode!(row)]
    )
  end

  defp known(source, name, old) do
    case Repo.query!(
           "SELECT new_id FROM history_imports WHERE source = $1 AND name = $2 AND old_id = $3",
           [source, name, old]
         ) do
      %{rows: [[new]]} -> new
      _ -> nil
    end
  end

  # The ID of the other table, as this database gave it. Without it, the row has no place here.
  defp remap(row, refs, source) do
    Enum.reduce_while(refs, {:ok, row}, fn {column, table}, {:ok, row} ->
      case row[column] do
        nil ->
          {:cont, {:ok, row}}

        old ->
          case known(source, table, to_string(old)) do
            nil -> {:halt, :left_out}
            new -> {:cont, {:ok, Map.put(row, column, String.to_integer(new))}}
          end
      end
    end)
  end
end
