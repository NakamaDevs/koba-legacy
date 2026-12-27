defmodule Koba.Api.Key do
  @moduledoc """
  The key of the API, in `~/.koba/api-key`. Each program of the same user can read it, so it stops
  other users and web pages. See `docs/specs/k29-use-koba-from-outside.md`.
  """

  import Bitwise

  require Logger

  @doc "Koba makes the key before its server starts. There is no process, so this gives `:ignore`."
  def child_spec(_options), do: %{id: __MODULE__, start: {__MODULE__, :start, []}}

  @doc "An error goes to the log, because the pages work without the API."
  def start do
    with {:error, reason} <- create(),
         do: Logger.error("Koba could not make the key of its API in #{path()}: #{reason}")

    :ignore
  end

  @doc "Makes the key when its file is missing. It changes no file that is there."
  def create do
    folder = Path.dirname(path())

    with :ok <- File.mkdir_p(folder),
         :ok <- File.chmod(folder, 0o700),
         {:error, :enoent} <- File.lstat(path()),
         :ok <- write(folder) do
      :ok
    else
      {:ok, _there} -> :ok
      {:error, reason} -> {:error, :file.format_error(reason)}
    end
  end

  # The file gets its name only when it is complete and private. The name can exist now, because
  # another server was first, and then its key stays.
  defp write(folder) do
    name = Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)
    new = Path.join(folder, "api-key.#{name}")

    try do
      with :ok <- File.write(new, "", [:exclusive]),
           :ok <- File.chmod(new, 0o600),
           :ok <- File.write(new, random() <> "\n"),
           {:error, :eexist} <- File.ln(new, path()),
           do: :ok
    after
      File.rm(new)
    end
  end

  defp random, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  @doc "If this is the key. When the file cannot give a key, no key is right, and the log says why."
  def check(given) do
    case read() do
      {:ok, key} ->
        if is_binary(given) and Plug.Crypto.secure_compare(given, key), do: :ok, else: :error

      {:error, reason} ->
        Logger.warning("The API of Koba refuses each request: #{path()} #{reason}")
        :error
    end
  end

  defp read do
    with {:ok, %{type: :regular} = file} <- File.lstat(path()),
         {:ok, folder} <- File.stat(Path.dirname(path())),
         {:ok, home} <- File.stat(Koba.Work.home()),
         # Another user that can write in the folder can also replace the file.
         true <-
           (file.mode &&& 0o077) == 0 and (folder.mode &&& 0o022) == 0 and file.uid == home.uid,
         {:ok, text} <- File.read(path()),
         [key] <- Regex.run(~r/\A[\w-]{43}(?=\n?\z)/, text) do
      {:ok, key}
    else
      {:error, :enoent} -> {:error, "is missing. Start Koba again to make a new key."}
      {:error, reason} -> {:error, "has an error: #{:file.format_error(reason)}"}
      {:ok, _other} -> {:error, "is not a normal file."}
      false -> {:error, "is not private: another user can use it."}
      nil -> {:error, "has no key of Koba. Remove it, and start Koba again."}
    end
  end

  defp path, do: Path.join(Koba.Work.home(), ".koba/api-key")
end
