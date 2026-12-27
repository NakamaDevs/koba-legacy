defmodule Koba.PrivateFile do
  @moduledoc """
  Makes and reads a file in `~/.koba` that other users must not read, or must not write. The key of the
  API and the files of the connector use it.
  """

  import Bitwise

  @doc "A new key: 32 random bytes as text."
  def random, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  @doc """
  Writes a private file. A file that is there stays, and the result is then `{:error, :eexist}`.
  """
  def create(path, text) do
    folder = Path.dirname(path)

    with :ok <- File.mkdir_p(folder),
         :ok <- File.chmod(folder, 0o700),
         {:error, :enoent} <- File.lstat(path) do
      write(folder, path, text)
    else
      {:ok, _there} -> {:error, :eexist}
      error -> error
    end
  end

  # The file gets its name only when it is complete and private. The name can exist now, because
  # another process was first, and then its file stays.
  defp write(folder, path, text) do
    name = Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)
    new = Path.join(folder, "#{Path.basename(path)}.#{name}")

    try do
      with :ok <- File.write(new, "", [:exclusive]),
           :ok <- File.chmod(new, 0o600),
           :ok <- File.write(new, text),
           do: File.ln(new, path)
    after
      File.rm(new)
    end
  end

  @doc """
  The text of a file that only the owner of `home` can write. With `:secret`, only this user can also
  read it. An error is a reason of the file system, `:not_a_file`, or `:not_private`.
  """
  def read(path, home, kind) do
    others = if kind == :secret, do: 0o077, else: 0o022

    with {:ok, %{type: :regular} = file} <- File.lstat(path),
         {:ok, folder} <- File.stat(Path.dirname(path)),
         {:ok, home} <- File.stat(home),
         # Another user that can write in the folder can also replace the file.
         true <-
           (file.mode &&& others) == 0 and (folder.mode &&& 0o022) == 0 and file.uid == home.uid do
      File.read(path)
    else
      {:error, reason} -> {:error, reason}
      {:ok, _other} -> {:error, :not_a_file}
      false -> {:error, :not_private}
    end
  end
end
