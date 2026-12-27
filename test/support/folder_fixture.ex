defmodule Koba.FolderFixture do
  @moduledoc """
  Makes the temporary folder of a test run and of each test, outside the checkout.

  Two runs in one checkout never have the same folder. A test gets its folder as `tmp_dir`:

      setup {Koba.FolderFixture, :folder}
  """

  @doc """
  Makes the folder of this run, and gives its real path.

  All temporary files of the run go there, and Git looks in no folder above it. It stops when the
  folder is in a Git repository: a Git command of a test could then change this repository.
  """
  def start_run! do
    random = Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)
    folder = Path.join(System.tmp_dir!(), "koba-test-#{System.pid()}-#{random}")
    File.mkdir_p!(folder)

    if Koba.GitFixture.repository?(folder) do
      File.rmdir!(folder)

      raise "The temporary folder #{folder} is in a Git repository, or Git cannot say that it is " <>
              "not. The tests could change this repository. Set TMPDIR to a folder outside it."
    end

    {path, 0} = System.cmd("pwd", ["-P"], cd: folder)
    folder = String.trim_trailing(path, "\n")
    System.put_env("TMPDIR", folder)
    System.put_env("GIT_CEILING_DIRECTORIES", Path.dirname(folder))
    folder
  end

  @doc "A new folder in the folder of the run. The end of the run removes it."
  def folder(_context) do
    folder = Path.join(System.tmp_dir!(), "test-#{System.unique_integer([:positive])}")
    File.mkdir!(folder)
    %{tmp_dir: folder}
  end
end
