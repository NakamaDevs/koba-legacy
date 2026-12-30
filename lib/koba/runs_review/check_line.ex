defmodule Koba.RunsReview.CheckLine do
  @moduledoc """
  The line of the complete checks of this computer (#152). `scripts/verify_check.pl` lets only one complete
  check work at a time. It writes its process and its folder in a lock file, and each check that waits writes
  a file in the folder of the line. This module only reads these files. A file can stay after a stop, so a
  process that is gone does not count.
  """

  @doc "The folder with the lock file. It is the same one that the script uses."
  def folder do
    home = System.user_home() || ""

    cache =
      System.get_env("XDG_CACHE_HOME") ||
        if(match?({:unix, :darwin}, :os.type()),
          do: Path.join(home, "Library/Caches"),
          else: Path.join(home, ".cache")
        )

    Path.join(cache, "koba")
  end

  @doc """
  Gives `%{works: entry or nil, waits: entries}`. An entry has `:process` and `:folder`. `alive?` says if a
  process exists.
  """
  def read(folder \\ folder(), alive? \\ &alive?/1) do
    works =
      case File.read(Path.join(folder, "verify.lock")) do
        {:ok, text} -> entry(text, alive?)
        _ -> nil
      end

    line = Path.join(folder, "verify.line")

    waits =
      case File.ls(line) do
        {:ok, names} ->
          names
          |> Enum.sort_by(&{String.length(&1), &1})
          |> Enum.flat_map(fn name ->
            case File.read(Path.join(line, name)) do
              {:ok, text} -> List.wrap(entry(text, alive?))
              _ -> []
            end
          end)

        _ ->
          []
      end

    %{works: works, waits: Enum.reject(waits, &(works && &1.process == works.process))}
  end

  defp entry(text, alive?) do
    with [_, process, folder] <- Regex.run(~r/\Aprocess (\d+) in ([^\n]*)/, text),
         true <- alive?.(process) do
      %{process: process, folder: folder}
    else
      _ -> nil
    end
  end

  defp alive?(process) do
    # `ps` also sees the process of another user.
    match?({_, 0}, Koba.Program.cmd("ps", ["-p", process], stderr_to_stdout: true))
  rescue
    _ -> false
  end
end
