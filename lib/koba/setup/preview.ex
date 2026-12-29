defmodule Koba.Setup.Preview do
  @moduledoc "Preview one repository from a saved workspace read. See K58."

  alias Koba.Computers.Message
  alias Koba.Config

  @name ~r|\A[a-zA-Z0-9][a-zA-Z0-9-]{0,38}/(?!\.{1,2}\z)[a-zA-Z0-9_.-]{1,100}\z|

  def build(%{config_error: nil} = report, %{"repository" => name} = fields)
      when is_binary(name) do
    name = String.trim(name)

    if name =~ @name do
      saved = Config.find(report.config, name)
      clones = clones(report, name)

      with {:ok, path} <- choose(clones, fields["path"], saved) do
        entry = saved || %{"repository" => canonical(report, name)}
        entry = Map.put(entry, "path", path)

        with {:ok, config} <-
               Config.normalize(%{"schema_version" => 1, "repositories" => [entry]}) do
          [result] = config["repositories"]

          {:ok,
           %{
             repository: result["repository"],
             local?: path != nil,
             existing?: saved != nil,
             json: Jason.encode!(result, pretty: true)
           }}
        end
      end
    else
      {:error, "Enter a repository as owner/name."}
    end
  end

  def build(%{config_error: nil}, _fields), do: {:error, "Enter a repository as owner/name."}
  def build(_report, _fields), do: {:error, "Correct the workspace settings first."}

  def names(report) do
    report.repositories
    |> Enum.map(& &1.repository)
    |> Enum.filter(&(is_binary(&1) and &1 =~ @name))
    |> Enum.uniq_by(&String.downcase/1)
    |> Enum.sort_by(&String.downcase/1)
  end

  def clones(report, name) when is_binary(name) do
    key = String.downcase(String.trim(name))

    for %{repository: repo, path: path} <- report.repositories,
        is_binary(repo),
        String.downcase(repo) == key,
        is_binary(path),
        uniq: true,
        do: path
  end

  def clones(_report, _name), do: []

  defp canonical(report, name) do
    key = String.downcase(name)
    Enum.find(names(report), name, &(String.downcase(&1) == key))
  end

  defp choose([], path, saved) when path in [nil, ""] do
    if saved && saved["path"],
      do: {:error, "The saved clone is missing. Check its folder and refresh the workspace."},
      else: {:ok, nil}
  end

  defp choose([path], choice, saved) when choice in [nil, ""] do
    if saved && saved["path"] && saved["path"] != path,
      do: {:error, "The saved folder changed. Choose the new clone."},
      else: choose([path], path, saved)
  end

  defp choose(_paths, choice, _saved) when choice in [nil, ""],
    do: {:error, "Choose one of the local clones."}

  defp choose(paths, choice, _saved) do
    if is_binary(choice) and choice in paths and
         (choice == "." or (Message.folder?(choice) and not String.contains?(choice, "\\"))),
       do: {:ok, choice},
       else: {:error, "Choose a current clone in this workspace."}
  end
end
