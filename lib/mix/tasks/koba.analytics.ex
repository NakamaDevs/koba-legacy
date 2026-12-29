defmodule Mix.Tasks.Koba.Analytics do
  @shortdoc "Reads or imports a bounded DuckDB delivery sample"
  @moduledoc """
  Read a summary, export typed JSON, or import typed JSON from standard input.

      mix koba.analytics summary --database /path/facts.duckdb --executable /path/duckdb --workspace example
      mix koba.analytics export --database /path/facts.duckdb --executable /path/duckdb --workspace example
      mix koba.analytics import --database /path/facts.duckdb --executable /path/duckdb --workspace example

  `--repository` and `--number` limit the selected records. Input is at most one megabyte.
  """
  use Mix.Task

  alias Koba.Analytics

  @keys ~w(workspace repository number run attempt step try state queued_at started_at finished_at observed_at)
  @dates ~w(queued_at started_at finished_at observed_at)
  @atom_keys Map.new(
               ~w(workspace repository number run attempt step try state queued_at started_at finished_at observed_at)a,
               &{Atom.to_string(&1), &1}
             )

  @impl true
  def run([action | args]) when action in ~w(summary export import) do
    {options, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          database: :string,
          executable: :string,
          workspace: :string,
          repository: :string,
          number: :string
        ]
      )

    if rest != [] or invalid != [], do: Mix.raise("Invalid analytics options")
    config = %{path: options[:database], executable: options[:executable], timeout: 10_000}

    scope =
      for key <- [:workspace, :repository, :number],
          value = options[key],
          value != nil,
          into: %{},
          do: {key, value}

    result =
      case action do
        "summary" -> Analytics.summary(config, scope)
        "export" -> Analytics.export(config, scope)
        "import" -> with {:ok, facts} <- input(), do: Analytics.import(config, scope, facts)
      end

    case result do
      :ok -> Mix.shell().info("Imported the facts.")
      {:ok, data} -> Mix.shell().info(Jason.encode!(data))
      {:error, reason} -> Mix.raise("Analytics failed: #{reason}")
    end
  end

  def run(_), do: Mix.raise("Use summary, export, or import. See mix help koba.analytics.")

  defp input do
    case IO.read(:stdio, 1_000_001) do
      data when is_binary(data) and byte_size(data) <= 1_000_000 ->
        case Jason.decode(data) do
          {:ok, rows} when is_list(rows) -> convert(rows)
          _ -> {:error, :invalid}
        end

      _ ->
        {:error, :limit}
    end
  end

  defp convert(rows) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, facts} ->
      case convert_row(row) do
        {:ok, fact} -> {:cont, {:ok, [fact | facts]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, facts} -> {:ok, Enum.reverse(facts)}
      error -> error
    end
  end

  defp convert_row(row) when is_map(row) do
    if Enum.sort(Map.keys(row)) == Enum.sort(@keys) do
      Enum.reduce_while(@keys, {:ok, %{}}, fn key, {:ok, fact} ->
        case convert_value(key, row[key]) do
          {:ok, value} -> {:cont, {:ok, Map.put(fact, Map.fetch!(@atom_keys, key), value)}}
          error -> {:halt, error}
        end
      end)
    else
      {:error, :invalid}
    end
  end

  defp convert_row(_), do: {:error, :invalid}
  defp convert_value(key, nil) when key in @dates, do: {:ok, nil}

  defp convert_value(key, value) when key in @dates and is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, time, _} -> {:ok, time}
      _ -> {:error, :invalid}
    end
  end

  defp convert_value(key, _) when key in @dates, do: {:error, :invalid}
  defp convert_value(_, value), do: {:ok, value}
end
