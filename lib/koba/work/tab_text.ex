defmodule Koba.Work.TabText do
  @moduledoc """
  The text of a tab that Koba saved before a new try took the tab (#72).

  Koba writes each text as `tab-TIME.txt` in the folder of the old try. This module only reads these
  files. It reads the newest files of a try and the end of each file, so that a page stays small.
  """

  alias Koba.Work

  @files 3
  @bytes 20_000

  @doc """
  The saved texts of one try, the oldest first. Each has the time of the save, the text, and `cut?`
  when the file was longer than the limit. A run on another computer has no local file.
  """
  def list(%{server: nil, id: "" <> run}, %{id: "" <> attempt}) do
    [Work.home(), ".koba/runs", run, attempt, "tab-*.txt"]
    |> Path.join()
    |> Path.wildcard()
    |> Enum.flat_map(&stamp/1)
    |> Enum.sort()
    |> Enum.take(-@files)
    |> Enum.flat_map(&read/1)
  end

  def list(_run, _attempt), do: []

  defp stamp(file) do
    with [_, digits] <- Regex.run(~r/tab-(\d{1,12})\.txt\z/, file),
         {:ok, at} <- DateTime.from_unix(String.to_integer(digits)) do
      [{DateTime.to_unix(at), at, file}]
    else
      _ -> []
    end
  end

  defp read({_seconds, at, file}) do
    with {:ok, %{size: size, type: :regular}} <- File.stat(file),
         {:ok, text} <- tail(file, size) do
      [%{at: at, text: String.replace_invalid(text, ""), cut?: size > @bytes}]
    else
      _ -> []
    end
  end

  defp tail(file, size) do
    with {:ok, device} <- :file.open(file, [:read, :binary, :raw]) do
      result = :file.pread(device, max(size - @bytes, 0), @bytes)
      :file.close(device)

      case result do
        {:ok, text} -> {:ok, text}
        :eof -> {:ok, ""}
        error -> error
      end
    end
  end
end
