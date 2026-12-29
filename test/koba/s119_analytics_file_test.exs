defmodule Koba.S119AnalyticsFileTest do
  use ExUnit.Case, async: true

  alias Koba.Analytics

  @scope %{workspace: "synthetic"}

  setup do
    root = Path.join(System.tmp_dir!(), "koba-s119-file-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    executable = System.get_env("KOBA_DUCKDB") || System.find_executable("duckdb")
    %{config: %{path: Path.join(root, "facts.duckdb"), executable: executable, timeout: 10_000}}
  end

  defp facts(observed) do
    start = ~U[2026-01-01 00:00:00Z]

    for i <- 1..500 do
      %{
        workspace: "synthetic",
        repository: "example/repo",
        number: "7",
        run: "run-#{i}",
        attempt: "attempt-#{i}",
        step: 9,
        try: 1,
        state: "done",
        queued_at: nil,
        started_at: start,
        finished_at: DateTime.add(start, 10),
        observed_at: DateTime.add(start, 60 + observed)
      }
    end
  end

  test "K68-AC4 a damaged file is not a busy file, and its bytes stay", %{config: config} do
    assert :ok = Analytics.record(config, facts(0))
    data = File.read!(config.path)

    # The first three blocks are the headers. Change one byte in each later block.
    damaged =
      for <<block::binary-size(4096) <- data>>, reduce: {0, []} do
        {i, blocks} when i < 3 ->
          {i + 1, [blocks, block]}

        {i, blocks} ->
          <<head::binary-size(200), byte, rest::binary>> = block
          {i + 1, [blocks, head, Bitwise.bxor(byte, 255), rest]}
      end
      |> elem(1)
      |> IO.iodata_to_binary()

    File.write!(config.path, damaged)
    assert {:error, :database} = Analytics.summary(config, @scope)
    assert {:error, :database} = Analytics.record(config, facts(1))
    assert File.read!(config.path) == damaged
  end

  test "K68-AC1 replay of a full batch keeps the count and the file size", %{config: config} do
    for i <- 1..3, do: assert(:ok = Analytics.record(config, facts(i)))
    size = File.stat!(config.path).size
    for i <- 4..15, do: assert(:ok = Analytics.record(config, facts(i)))
    assert {:ok, %{sample: 500}} = Analytics.summary(config, @scope)
    assert File.stat!(config.path).size <= 2 * size
  end
end
