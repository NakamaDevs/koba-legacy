defmodule Koba.Stories.CLI do
  @moduledoc "Run local story checks. No database, tracker or release process is necessary."
  import Bitwise

  @usage """
  Usage
    elixir scripts/stories.exs lint [FILE.md ...]
    elixir scripts/stories.exs format --check [FILE.md ...]
    elixir scripts/stories.exs format --write [FILE.md ...]

  Without file names, check the Markdown files in docs/design.
  Supply story files and the files with their Gherkin examples together.
  """

  def run(["lint" | files]), do: process(:lint, files)
  def run(["format", "--check" | files]), do: process(:check, files)
  def run(["format", "--write" | files]), do: process(:write, files)
  def run([flag]) when flag in ["--help", "-h"], do: usage(0)
  def run(_), do: usage(2)

  defp usage(status) do
    IO.puts(@usage)
    status
  end

  defp process(action, paths) do
    paths = if paths == [], do: Path.wildcard("docs/design/*.md"), else: paths

    if Enum.any?(paths, &String.starts_with?(&1, "-")) do
      usage(2)
    else
      with {:ok, files} <- read_files(Enum.uniq_by(paths, &Path.expand/1), action),
           {:ok, output} <- Koba.Stories.check(Enum.map(files, &{&1.path, &1.input})) do
        changes =
          for {file, {_, text}} <- Enum.zip(files, output), text != file.input, do: {file, text}

        finish(action, changes, length(files))
      else
        {:error, errors} when is_list(errors) ->
          Enum.each(errors, fn error ->
            IO.puts("#{error.path}:#{error.line}: [#{error.rule}] #{error.message}")
          end)

          1

        {:error, path, error} ->
          report(path, error)
      end
    end
  end

  defp read_files(paths, action) do
    Enum.reduce_while(paths, {:ok, []}, fn path, {:ok, files} ->
      with {:ok, %{type: :regular} = stat} <- File.lstat(path),
           true <- action != :write or (stat.links == 1 and safe_parent?(path)),
           {:ok, input} <- File.read(path) do
        {:cont, {:ok, [%{path: path, input: input, stat: stat} | files]}}
      else
        {:error, reason} -> {:halt, {:error, path, reason}}
        _ -> {:halt, {:error, path, :unsafe}}
      end
    end)
    |> case do
      {:ok, files} -> {:ok, Enum.reverse(files)}
      error -> error
    end
  end

  defp finish(:check, [_ | _] = changes, _) do
    for {file, text} <- changes do
      line =
        Enum.zip(String.split(file.input, ~r/\r\n|\n|\r/), String.split(text, ~r/\r\n|\n|\r/))
        |> Enum.find_index(fn {before, next} -> before != next end)

      IO.puts("#{file.path}:#{(line || 0) + 1}: [format] Run format --write on the same files.")
    end

    1
  end

  defp finish(:write, changes, _), do: prepare(changes, [])

  defp finish(_, _, count) do
    IO.puts("Checked #{count} #{if count == 1, do: "file", else: "files"}.")
    0
  end

  # Do not let a linked directory redirect an edit.
  defp safe_parent?(file) do
    parent = Path.dirname(file)

    parent == file or
      (match?({:ok, %{type: :directory}}, File.lstat(parent)) and safe_parent?(parent))
  end

  # Prepare all files in their own directories before the first rename.
  # Each rename is atomic. File systems do not offer one transaction across directories.
  defp prepare([{file, text} | rest], staged) do
    name = ".stories-" <> Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
    tmp = Path.join(Path.dirname(file.path), name)

    case File.open(tmp, [:binary, :write, :exclusive], fn device ->
           with :ok <- File.chmod(tmp, band(file.stat.mode, 0o777)) do
             IO.binwrite(device, text)
           end
         end) do
      {:ok, :ok} -> prepare(rest, [{file, tmp} | staged])
      {:ok, {:error, reason}} -> abort([{file, tmp} | staged], file.path, reason)
      {:error, reason} -> abort(staged, file.path, reason)
    end
  end

  defp prepare([], staged) do
    case Enum.find(staged, fn {file, _} -> not unchanged?(file) end) do
      {file, _} -> abort(staged, file.path, :changed)
      nil -> install(Enum.reverse(staged))
    end
  end

  defp install([]), do: 0

  defp install([{file, tmp} | rest] = staged) do
    with true <- unchanged?(file),
         :ok <- File.rename(tmp, file.path) do
      IO.puts("Formatted #{file.path}")
      install(rest)
    else
      false -> abort(staged, file.path, :changed)
      {:error, reason} -> abort(staged, file.path, reason)
    end
  end

  defp abort(staged, path, reason) do
    Enum.each(staged, fn {_, tmp} -> File.rm(tmp) end)
    report(path, reason)
  end

  defp unchanged?(file) do
    with true <- safe_parent?(file.path),
         {:ok, stat} <- File.lstat(file.path),
         true <- %{stat | atime: file.stat.atime} == file.stat do
      File.read(file.path) == {:ok, file.input}
    else
      _ -> false
    end
  end

  defp report(path, reason) do
    text =
      case reason do
        :unsafe -> "Use a regular file. Do not format a link."
        :changed -> "The file changed. Check it again."
        other -> :file.format_error(other)
      end

    IO.puts("#{path}:1: [file] #{text}")
    1
  end
end
