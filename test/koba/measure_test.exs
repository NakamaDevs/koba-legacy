defmodule Koba.MeasureTest do
  @moduledoc """
  `scripts/measure.pl`, the command that measures the complete check (#153, K89-AC1). Each test uses a false
  complete check, so no test of Koba starts here.
  """
  use ExUnit.Case, async: true

  @script Path.expand("scripts/measure.pl")

  setup context do
    %{tmp_dir: root} = Koba.FolderFixture.folder(context)
    File.mkdir_p!(Path.join(root, "tmp/test-results"))
    %{root: root}
  end

  # The false check writes the files that scripts/test_run.pl writes.
  defp check!(root, status) do
    path = Path.join(root, "check.sh")

    File.write!(path, """
    #!/bin/sh
    now=$(date +%s)
    cat > tmp/test-results/run.json <<JSON
    {"started": $now, "seconds": 7, "content": "abc", "part_seconds": {"1": 5, "2": 7}}
    JSON
    cat > tmp/test-results/part-1.jsonl <<JSON
    {"file":"test/slow_test.exs","name":"test a","state":"passed","microseconds":2500000}
    {"file":"test/slow_test.exs","name":"test b","state":"passed","microseconds":1500000}
    {"file":"test/fast_test.exs","name":"test c","state":"failed","microseconds":100000}
    {"file":"test/fast_test.exs","name":"test d","state":"skipped","microseconds":0}
    JSON
    exit #{status}
    """)

    File.chmod!(path, 0o755)
    path
  end

  defp measure(root, name, runs, command) do
    System.cmd("perl", [@script, name, to_string(runs)],
      cd: root,
      stderr_to_stdout: true,
      env: [{"KOBA_MEASURE_COMMAND", command}, {"KOBA_MEASURE_FOLDER", "evidence"}]
    )
  end

  defp record(root, name),
    do: root |> Path.join("evidence/#{name}.json") |> File.read!() |> Jason.decode!()

  # Another complete run of the tests on this computer makes a run not count. That is correct, and this
  # test cannot prevent it, so it reads what the script decided.
  defp counted?(root, name), do: record(root, name)["counted"]

  test "K89-AC1 each run has the seconds, the parts, the slowest files, the tests, the failures, the load, and the status",
       %{root: root} do
    {output, status} = measure(root, "start", 3, check!(root, 0))

    for run <- 1..3 do
      record = record(root, "start-#{run}")
      assert %{"name" => "start", "run" => ^run, "status" => 0, "tests" => 4} = record
      assert record["failures"] == 1
      assert record["skipped"] == 1
      assert record["part_seconds"] == %{"1" => 5, "2" => 7}
      assert record["test_seconds"] == 7
      assert is_integer(record["seconds"])
      assert is_number(record["load_before"]) and is_number(record["load_after"])
      assert is_boolean(record["counted"])

      assert record["slowest_files"] == [
               %{"file" => "test/slow_test.exs", "seconds" => 4.0},
               %{"file" => "test/fast_test.exs", "seconds" => 0.1}
             ]
    end

    if Enum.all?(1..3, &counted?(root, "start-#{&1}")) do
      assert status == 0
      assert output =~ ~r/Middle value of 3 runs: \d+ seconds/
    else
      assert status == 1
      assert output =~ "NOT COUNTED: another complete check worked"
      assert output =~ "This is not a measurement."
    end
  end

  test "K89-AC1 a red run is in the record, and it is not a measurement", %{root: root} do
    {output, 1} = measure(root, "end", 1, check!(root, 3))
    assert %{"status" => 3, "failures" => 1} = record(root, "end-1")
    assert output =~ "Only 0 of 1 runs passed and count. This is not a measurement."
  end

  test "K89-AC1 the result files of an older run are not the numbers of this run", %{root: root} do
    File.write!(Path.join(root, "tmp/test-results/run.json"), ~s({"started": 1, "seconds": 9}))

    File.write!(
      Path.join(root, "tmp/test-results/part-1.jsonl"),
      ~s({"file":"a","state":"passed"}\n)
    )

    measure(root, "old", 1, "true")
    record = record(root, "old-1")
    refute Map.has_key?(record, "tests")
    refute Map.has_key?(record, "slowest_files")
    assert record["status"] == 0
  end

  test "the name and the number of runs must be simple", %{root: root} do
    assert {"usage: measure.pl NAME [RUNS]\n", status} = measure(root, "../x", 1, "true")
    assert status != 0
    assert {"usage: measure.pl NAME [RUNS]\n", _} = measure(root, "start", 0, "true")
  end
end
