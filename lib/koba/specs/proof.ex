defmodule Koba.Specs.Proof do
  @moduledoc """
  The proof of the criteria of the specs of a repository, for a page (#40).

  `scripts/specs.pl`, the program of `mise run checks:specs`, writes `tmp/test-results/specs.json`. This
  module reads that file, and it decides nothing again: a page says the same as the command. It starts no
  program.

  A folder without the file has no proof. A folder without a criterion in `docs/specs` has no specs, and a
  page never calls that "certified".
  """

  alias Koba.Walkthrough.Step
  alias Koba.Workspace

  @path "tmp/test-results/specs.json"
  @specs "docs/specs"
  @note "Passing tests prove the written criteria. They do not prove that the software has no faults."
  # A criterion with one of these results is not proven.
  @open %{
    "gap" => "An old gap",
    "missing" => "No test that passed proves it",
    "failed" => "A test of it failed"
  }

  @doc "The sentence that the command prints, and that each page with a proof shows."
  def note, do: @note

  @doc """
  The proof for the page of a ticket, or nil when the repository has no folder on this computer. It
  comes from the worktree of one of the three newest runs, or from the clone of the repository.
  """
  def read(repository, runs) do
    folders = Enum.map(Enum.take(runs, 3), &Step.folder/1) ++ [Workspace.clone(repository)]
    read(Enum.filter(folders, &is_binary/1))
  rescue
    _ -> nil
  end

  @doc """
  The proof from the first folder that has the file of the command. Without a file, the first folder that
  is there says if the repository has specs.

  - `%{state: :checked, proven:, criteria:, open:, at:, current?:}`: `open` has each criterion that is not
    proven, with its reason. `current?` is false when the command had results of other files.
  - `%{state: :unchecked}`: the repository has specs, and the command did not run here.
  - `%{state: :none}`: the repository has no criterion.
  """
  def read(folders) when is_list(folders) do
    Enum.find_value(folders, &file(Path.join(&1, @path))) ||
      Enum.find_value(folders, fn folder ->
        if File.dir?(folder), do: %{state: if(specs?(folder), do: :unchecked, else: :none)}
      end)
  end

  @doc "Reads one file of the command. Nil when it is not there, or when it is not such a file."
  def file(path) do
    with {:ok, text} <- File.read(path),
         {:ok, %{"proven" => proven, "criteria" => criteria, "list" => list} = report}
         when is_integer(proven) and is_integer(criteria) and is_list(list) <- Jason.decode(text) do
      at =
        case File.stat(path, time: :posix) do
          {:ok, %{mtime: seconds}} -> DateTime.from_unix!(seconds)
          _ -> nil
        end

      %{
        state: :checked,
        proven: proven,
        criteria: criteria,
        open: for(%{"result" => result} = one <- list, is_map_key(@open, result), do: open(one)),
        at: at,
        current?: report["other_content"] != true
      }
    else
      _ -> nil
    end
  end

  defp open(%{"result" => result} = one) do
    reason =
      if is_binary(one["reason"]) and one["reason"] != "", do: ": #{one["reason"]}", else: ""

    %{
      id: to_string(one["id"]),
      title: to_string(one["title"]),
      spec: to_string(one["spec"]),
      reason: @open[result] <> reason
    }
  end

  # The same line that the command reads as a criterion.
  defp specs?(folder) do
    [folder, @specs, "*.md"]
    |> Path.join()
    |> Path.wildcard()
    |> Enum.any?(fn path ->
      case File.read(path) do
        {:ok, text} -> text =~ ~r/^\s*Scenario(?: Outline)?:\s*K[0-9]+-AC[0-9]+\b/m
        _ -> false
      end
    end)
  end
end
