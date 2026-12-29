defmodule Mix.Tasks.Koba.Control do
  @shortdoc "Checks a proposed control without executing it"
  @moduledoc """
  Preview a control against a local registry. This command does not authenticate a person or node.

      mix koba.control --registry /private/registry.json --workspace workspace-id --version HASH --node local --repository example/app --number 7 --action read
  """
  use Mix.Task
  alias Koba.Control.Preview
  alias Koba.Workspaces.Registry

  @impl true
  def run(args) do
    {options, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          registry: :string,
          workspace: :string,
          version: :string,
          node: :string,
          repository: :string,
          number: :string,
          action: :string
        ]
      )

    if rest != [] or invalid != [], do: Mix.raise("Invalid control options")

    request = %{
      workspace_id: options[:workspace],
      version: options[:version],
      node: options[:node],
      repository: options[:repository],
      number: options[:number],
      action: options[:action]
    }

    with {:ok, registry} <- Registry.load(options[:registry]),
         {:ok, result} <- Preview.check(registry, request) do
      Mix.shell().info(Jason.encode!(result))
    else
      {:error, reason} -> Mix.raise("Control preview failed: #{reason}")
    end
  end
end
