defmodule Koba.Connector.Key do
  @moduledoc """
  The own key of this computer, in `~/.koba/connector-key`. Only its hash goes to the server with a
  code. An error never has a part of the key.
  """

  alias Koba.PrivateFile

  @doc "The key, or an error with a text for the owner."
  def read(home) do
    path = path(home)

    with {:ok, text} <- PrivateFile.read(path, home, :secret),
         [key] <- Regex.run(~r/\A[\w-]{43}(?=\n?\z)/, text) do
      {:ok, key}
    else
      {:error, :enoent} ->
        {:error, "This computer has no key. Add it first: mise exec -- mix koba.connector --add"}

      {:error, :not_a_file} ->
        {:error, "#{path} is not a normal file."}

      {:error, :not_private} ->
        {:error, "#{path} is not private: another user can use it."}

      {:error, reason} ->
        failed(path, reason)

      nil ->
        {:error, "#{path} has no key of Koba. Add this computer again."}
    end
  end

  @doc "Makes a new key beside the present one. `accept/1` gives it the final name."
  def new(home) do
    forget(home)
    key = PrivateFile.random()

    case PrivateFile.create(new_path(home), key <> "\n") do
      :ok -> {:ok, key}
      {:error, reason} -> failed(new_path(home), reason)
    end
  end

  @doc "The server knows the new key, so it replaces the present one."
  def accept(home) do
    with {:error, reason} <- File.rename(new_path(home), path(home)),
         do: failed(path(home), reason)
  end

  @doc "Removes the new key, because no server knows it."
  def forget(home), do: File.rm(new_path(home))

  defp failed(path, reason), do: {:error, "#{path} has an error: #{:file.format_error(reason)}"}

  defp path(home), do: Path.join(home, ".koba/connector-key")
  defp new_path(home), do: path(home) <> ".new"
end
