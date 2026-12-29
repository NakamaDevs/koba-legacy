defmodule Mix.Tasks.Koba.Analytics do
  @shortdoc "Reads or imports a bounded DuckDB delivery sample"
  @moduledoc """
  Read a summary, export typed JSON, seal an export, or import typed JSON from standard input.

      mix koba.analytics summary --database /path/facts.duckdb --executable /path/duckdb --workspace example
      mix koba.analytics export --database /path/facts.duckdb --executable /path/duckdb --workspace example
      mix koba.analytics seal --database /path/facts.duckdb --executable /path/duckdb --workspace example
      mix koba.analytics import --database /path/facts.duckdb --executable /path/duckdb --workspace example

  `seal` writes an export with a digest. `import` reads a list of facts or a sealed export, and it refuses a
  sealed export whose digest is wrong. An export has the origin, the revision, the cost, and the tokens of
  each fact, and an import keeps them.

  `--repository` and `--number` limit the selected records. Input is at most one megabyte.
  """
  use Mix.Task

  alias Koba.Analytics

  @impl true
  def run([action | args]) when action in ~w(summary export seal import) do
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
        "summary" ->
          Analytics.summary(config, scope)

        "export" ->
          Analytics.export(config, scope)

        "seal" ->
          with {:ok, facts} <- Analytics.export(config, scope),
               do: {:ok, Analytics.Seal.seal(facts)}

        "import" ->
          with {:ok, facts} <- input(), do: Analytics.import(config, scope, facts)
      end

    case result do
      :ok -> Mix.shell().info("Imported the facts.")
      {:ok, data} -> Mix.shell().info(Jason.encode!(data))
      {:error, reason} -> Mix.raise("Analytics failed: #{reason}")
    end
  end

  def run(_), do: Mix.raise("Use summary, export, seal, or import. See mix help koba.analytics.")

  defp input do
    case IO.read(:stdio, 1_000_001) do
      data when is_binary(data) and byte_size(data) <= 1_000_000 ->
        case Jason.decode(data) do
          {:ok, rows} when is_list(rows) -> Analytics.Seal.facts(rows)
          # A sealed export. A wrong seal is an error, so a changed file does not go in.
          {:ok, %{} = sealed} -> Analytics.Seal.open(sealed)
          _ -> {:error, :invalid}
        end

      _ ->
        {:error, :limit}
    end
  end
end
