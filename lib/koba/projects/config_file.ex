defmodule Koba.Projects.ConfigFile do
  @moduledoc """
  Changes `koba.json` from a page, one change at a time. It reads the file again, checks the new content with
  the rules of `Koba.Config`, keeps a copy of the old file, and puts the new file in its place in one step.
  A file with an error stays as it is.
  """

  alias Koba.{Config, Workspace}

  @doc "`change` gets the content and gives the new one, or `{:error, reason}`. Gives `:ok` or `{:error, reason}`."
  def update(change) do
    path = Workspace.config_path()

    cond do
      Workspace.config_text() ->
        {:error,
         "The projects come from KOBA_CONFIG_JSON, so there is no file to write. Change it there."}

      true ->
        with {:ok, config} <- Config.load(path),
             %{} = new <- change.(config),
             {:ok, new} <- Config.normalize(new) do
          write(path, Config.encode(new))
        else
          {:error, reason} -> {:error, reason}
          _ -> {:error, "Koba cannot make this change"}
        end
    end
  end

  defp write(path, text) do
    copy = path <> ".before"
    new = path <> ".new"

    with :ok <- backup(path, copy),
         :ok <- File.write(new, text),
         :ok <- File.rename(new, path) do
      Workspace.read_config()
    else
      {:error, reason} when is_atom(reason) ->
        File.rm(new)
        {:error, "Koba cannot write koba.json: #{:file.format_error(reason)}"}

      error ->
        error
    end
  end

  defp backup(path, copy) do
    case File.copy(path, copy) do
      {:ok, _} -> :ok
      # The first file of a workspace has nothing before it.
      {:error, :enoent} -> :ok
      error -> error
    end
  end

  @doc "The entry of a repository, new or changed by `change`. For `update/1`."
  def entry(config, repository, change) do
    name = String.downcase(repository)

    if Config.find(config, repository) do
      entries =
        for entry <- config["repositories"] do
          if String.downcase(entry["repository"]) == name, do: change.(entry), else: entry
        end

      %{config | "repositories" => entries}
    else
      %{
        config
        | "repositories" => config["repositories"] ++ [change.(%{"repository" => repository})]
      }
    end
  end
end
