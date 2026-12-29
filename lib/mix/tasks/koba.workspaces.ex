defmodule Mix.Tasks.Koba.Workspaces do
  @shortdoc "Previews and maintains a local workspace registry"
  @moduledoc """
  Use an explicit registry file in an existing private directory. Paths and account values are not printed.

      mix koba.workspaces preview --registry /private/registry.json --config /path/koba.json --root /path/workspace --node local
      mix koba.workspaces import --registry /private/registry.json --config /path/koba.json --root /path/workspace --node local
      mix koba.workspaces validate --registry /private/registry.json
      mix koba.workspaces create --registry /private/registry.json --workspace team-a --name Team --role owner
      mix koba.workspaces revise --registry /private/registry.json --workspace team-a --version HASH

  The `revise` command reads one JSON object from standard input. It must have exactly `roots`,
  `repositories`, and `policy`. The version must be the current version. A change keeps older versions.
  """
  use Mix.Task
  alias Koba.{Config, Workspaces.Registry}

  @impl true
  def run([action | args]) when action in ~w(preview import validate create revise) do
    {options, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          registry: :string,
          config: :string,
          root: :string,
          node: :string,
          name: :string,
          workspace: :string,
          role: :string,
          version: :string
        ]
      )

    if rest != [] or invalid != [], do: Mix.raise("Invalid workspace options")

    case execute(action, options) do
      {:ok, data} -> Mix.shell().info(Jason.encode!(data))
      {:error, reason} when is_atom(reason) -> Mix.raise("Workspace registry failed: #{reason}")
      {:error, _} -> Mix.raise("Workspace registry failed: invalid configuration")
    end
  end

  def run(_),
    do:
      Mix.raise("Use preview, import, validate, create, or revise. See mix help koba.workspaces.")

  defp execute("validate", options) do
    with {:ok, registry} <- Registry.load(options[:registry]), do: {:ok, public_view(registry)}
  end

  defp execute("preview", options) do
    with {:ok, config, root} <- legacy(options),
         {:ok, registry} <- read_or_empty(options[:registry]),
         {:ok, preview} <- Registry.preview_import(registry, config, root),
         do: {:ok, preview}
  end

  defp execute("import", options) do
    with {:ok, config, root} <- legacy(options),
         {:ok, id} <-
           Registry.update(options[:registry], fn registry ->
             Registry.import_legacy(registry, config, root)
           end),
         do: {:ok, %{workspace_id: id}}
  end

  defp execute("create", options) do
    Registry.update(options[:registry], fn registry ->
      with {:ok, updated} <-
             Registry.create(registry, options[:workspace], options[:name], options[:role]),
           do: {:ok, updated, %{workspace_id: options[:workspace]}}
    end)
  end

  defp execute("revise", options) do
    with {:ok, data} <- input(),
         {:ok, version} <-
           Registry.update(options[:registry], fn registry ->
             with {:ok, current} <- Registry.revision(registry, options[:workspace]),
                  expected = if(options[:version] == "none", do: nil, else: options[:version]),
                  true <-
                    (is_binary(options[:version]) and current.version == expected) ||
                      {:error, :changed},
                  do:
                    Registry.configure(
                      registry,
                      options[:workspace],
                      data["roots"],
                      data["repositories"],
                      data["policy"]
                    )
           end),
         do: {:ok, %{workspace_id: options[:workspace], version: version}}
  end

  defp legacy(options) do
    path = options[:config]
    root = %{"node" => options[:node], "name" => "main", "path" => options[:root]}

    with true <- is_binary(path) and Path.type(path) == :absolute and File.regular?(path),
         {:ok, config} <- Config.load(path),
         do: {:ok, config, root},
         else: (_ -> {:error, :invalid})
  end

  defp read_or_empty(path) do
    case Registry.load(path) do
      {:error, :not_found} -> {:ok, Registry.empty()}
      result -> result
    end
  end

  defp input do
    case IO.read(:stdio, 1_000_001) do
      text when is_binary(text) and byte_size(text) <= 1_000_000 ->
        case Jason.decode(text) do
          {:ok, data} when is_map(data) ->
            if Enum.sort(Map.keys(data)) == ~w(policy repositories roots),
              do: {:ok, data},
              else: {:error, :invalid}

          _ ->
            {:error, :invalid}
        end

      _ ->
        {:error, :invalid}
    end
  end

  defp public_view(registry) do
    for workspace <- registry["workspaces"] do
      case Registry.pin(registry, workspace["id"]) do
        {:ok, snapshot} ->
          %{
            id: workspace["id"],
            name: workspace["name"],
            role: workspace["role"],
            version: snapshot.version,
            roots: Enum.map(snapshot.roots, &Map.take(&1, ~w(node name))),
            repositories: Enum.map(snapshot.repositories, &Map.take(&1, ~w(repository root)))
          }

        _ ->
          %{id: workspace["id"], name: workspace["name"], role: workspace["role"], version: nil}
      end
    end
  end
end
