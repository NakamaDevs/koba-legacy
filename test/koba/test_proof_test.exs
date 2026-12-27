defmodule Koba.TestProofTest do
  @moduledoc """
  Reads the record of the complete runs of K32 in `evidence/k32/`. `NOTES.md` there says how to make it.
  A computer with other work cannot make these runs again in each test.
  """
  use ExUnit.Case, async: true

  @folder "evidence/k32"

  test "K32-AC5 no test of the base is missing" do
    before = names("names-before.txt")
    later = names("names-after.txt")

    assert length(before) == 742
    assert before -- later == []
    assert length(later) >= length(before)
    assert Enum.uniq(later) == later

    for run <- runs() do
      names = if run["code"] == "before", do: before, else: later
      assert run["tests"] == to_string(length(names)), inspect(run)
      assert run["skipped"] == "0", inspect(run)
    end
  end

  test "K32-AC6 the time after is less than half of the time before" do
    runs = Enum.filter(runs(), &(&1["priority"] == "plain"))

    assert Enum.map(runs, & &1["code"]) == ~w(before after before after before after)

    for run <- runs do
      assert_good(run)
      # Another full test run at the same time changes the time.
      assert run["other_run"] == "no", inspect(run)
    end

    [before, later] =
      for code <- ~w(before after) do
        times = for %{"code" => ^code} = run <- runs, do: String.to_integer(run["seconds"])
        times |> Enum.sort() |> Enum.at(1)
      end

    assert later * 2 < before
  end

  test "K32-AC7 ten complete runs of one code have no failure" do
    # The second file has the runs after the rebase and after the corrections of step 11. NOTES.md has
    # the command for their digest. The spec says which later change needs new runs.
    for {file, base, tests} <- [
          {"runs.csv", "6487d66", "752"},
          {"runs-new-base.csv", "916547e", "831"}
        ] do
      runs = Enum.filter(runs(file), &(&1["priority"] == "nice"))

      assert length(runs) == 10, file

      for run <- runs do
        assert_good(run)
        assert run["skipped"] == "0", inspect(run)
        assert run["code"] == "after", inspect(run)
        assert run["base"] == base, inspect(run)
        assert run["tests"] == tests, inspect(run)
      end

      assert [_] = runs |> Enum.map(& &1["digest"]) |> Enum.uniq()

      # Each part has its seed, and two parts that start at the same time can have the same one.
      seeds = for run <- runs, do: String.split(run["seeds"])
      assert Enum.all?(seeds, &(length(&1) == 3))
      assert Enum.uniq(seeds) == seeds
    end
  end

  defp assert_good(run) do
    assert run["status"] == "0", inspect(run)
    assert run["failures"] == "0", inspect(run)
    for load <- ~w(load_start load_end), do: assert({_, ""} = Float.parse(run[load]))
  end

  defp names(file),
    do: @folder |> Path.join(file) |> File.read!() |> String.split("\n", trim: true)

  defp runs(file \\ "runs.csv") do
    [head | lines] = names(file)
    for line <- lines, do: Map.new(Enum.zip(String.split(head, ","), String.split(line, ",")))
  end
end
