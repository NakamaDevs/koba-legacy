defmodule Koba.Connector.Settings do
  @moduledoc """
  Reads `~/.koba/connector.json`, which decides what the server can see. Koba never writes this file.
  See decisions 5, 22, and 23 of `docs/specs/k34-many-computers.md`.
  """

  alias Koba.PrivateFile

  @here ["127.0.0.1", "localhost", "::1"]
  @address "server must be an address such as http://127.0.0.1:4150"

  @doc "The address of the server as a `URI`, and the folders. An error is a text for the owner."
  def read(home) do
    path = Path.join(home, ".koba/connector.json")

    with {:ok, text} <- PrivateFile.read(path, home, :public),
         {:ok, %{} = file} <- Jason.decode(text),
         :ok <- fields(file, ~w(server folders), ~w(forbid)),
         {:ok, server} <- server(file["server"]),
         {:ok, folders} <- folders(file["folders"], home),
         {:ok, forbid} <- forbid(Map.get(file, "forbid", [])) do
      {:ok, %{server: server, folders: folders, forbid: forbid}}
    else
      {:error, :enoent} -> {:error, "#{path} is missing. README.md has an example."}
      {:error, :not_a_file} -> {:error, "#{path} is not a normal file."}
      {:error, :not_private} -> {:error, "#{path} is not safe: another user can write it."}
      {:error, "" <> text} -> {:error, "#{path} has an error: #{text}"}
      {:error, reason} when is_atom(reason) -> {:error, "#{path}: #{:file.format_error(reason)}"}
      _ -> {:error, "#{path} is not a JSON object."}
    end
  end

  # The text names no value: an address can have a password.
  defp server(text) when is_binary(text) do
    with {:ok, %URI{host: "" <> host, userinfo: nil, query: nil, fragment: nil} = uri}
         when host != "" <- URI.new(text),
         true <- uri.path in [nil, "/"] do
      cond do
        uri.scheme == "https" -> {:ok, uri}
        uri.scheme == "http" and host in @here -> {:ok, uri}
        uri.scheme == "http" -> {:error, "http:// is only for this computer. Use https://"}
        true -> {:error, @address}
      end
    else
      _ -> {:error, @address}
    end
  end

  defp server(_other), do: {:error, @address}

  # What no step can do on this computer: push, merge, release, or deploy. The server cannot change this.
  defp forbid(list) do
    if is_list(list) and list -- Koba.Computers.Message.actions() == [],
      do: {:ok, list},
      else: {:error, "forbid must be a list with push, merge, release, or deploy"}
  end

  defp folders([_ | _] = folders, home) do
    found = Enum.map(folders, &folder(&1, home))
    names = for {:ok, folder} <- found, do: String.downcase(folder.name)

    cond do
      error = Enum.find(found, &match?({:error, _}, &1)) -> error
      Enum.uniq(names) != names -> {:error, "two folders have the same name"}
      true -> {:ok, for({:ok, folder} <- found, do: folder)}
    end
  end

  defp folders(_other, _home), do: {:error, "folders must be a list with one folder or more"}

  defp folder(%{} = folder, home) do
    skip = Map.get(folder, "skip", [])

    with :ok <- fields(folder, ~w(name path), ~w(skip)),
         {:name, true} <- {:name, name?(folder["name"])},
         {:ok, path} <- path(folder["path"], home),
         {:skip, true} <- {:skip, is_list(skip) and Enum.all?(skip, &below?/1)} do
      {:ok, %{name: folder["name"], path: path, skip: Enum.map(skip, &String.trim(&1, "/"))}}
    else
      {:name, _} -> {:error, "the name of a folder has 1 to 40 letters, digits, ., _, and -"}
      {:skip, _} -> {:error, "skip must be a list of folders below the path"}
      error -> error
    end
  end

  defp folder(_other, _home), do: {:error, "a folder must have a name and a path"}

  defp name?(name),
    do: is_binary(name) and name =~ ~r/\A[A-Za-z0-9_.-]{1,40}\z/ and name not in [".", ".."]

  defp path("~", home), do: {:ok, home}
  defp path("~/" <> path, home), do: {:ok, Path.expand(path, home)}
  defp path("/" <> _ = path, _home), do: {:ok, Path.expand(path)}
  defp path(_other, _home), do: {:error, "the path of a folder must start with / or ~/"}

  # The search compares these names with its own, so `./old` would skip nothing.
  defp below?(path) do
    is_binary(path) and path != "" and Path.type(path) == :relative and
      not Enum.any?(String.split(String.trim(path, "/"), "/"), &(&1 in ["", ".", ".."]))
  end

  defp fields(map, needed, optional) do
    cond do
      Enum.any?(needed, &(not is_map_key(map, &1))) -> {:error, "a field is missing"}
      Map.keys(map) -- (needed ++ optional) != [] -> {:error, "it has an unknown field"}
      true -> :ok
    end
  end
end
