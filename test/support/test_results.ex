defmodule Koba.TestResults do
  @moduledoc """
  Writes the result of each test to a file, one JSON line for each test.

  `scripts/test_run.pl` names the folder in `KOBA_TEST_RESULTS`. `scripts/specs.pl` reads the files, to prove
  each criterion of the specs with a test that ran and passed (#40). `scripts/measure.pl` reads the seconds
  of each file (#153). Without `KOBA_TEST_RESULTS`, `mix test` writes nothing.
  """
  use GenServer

  @doc "The formatters of ExUnit: the usual one, and this one when a folder for the results has a name."
  def formatters do
    case System.get_env("KOBA_TEST_RESULTS") do
      folder when folder in [nil, ""] -> [ExUnit.CLIFormatter]
      _ -> [ExUnit.CLIFormatter, __MODULE__]
    end
  end

  @impl true
  def init(_options) do
    folder = System.fetch_env!("KOBA_TEST_RESULTS")
    File.mkdir_p!(folder)
    # Each part has its own database, so the name of the database is the name of the part.
    part = System.get_env("KOBA_TEST_DATABASE") || "process_#{System.pid()}"
    {:ok, File.open!(Path.join(folder, "part-#{part}.jsonl"), [:write, :utf8])}
  end

  @impl true
  def handle_cast({:test_finished, %ExUnit.Test{} = test}, file) do
    IO.write(file, [Jason.encode!(line(test)), "\n"])
    {:noreply, file}
  end

  def handle_cast({:suite_finished, _}, file) do
    File.close(file)
    {:noreply, file}
  end

  def handle_cast(_, file), do: {:noreply, file}

  @doc "The line of one test. A test that did not run and a test that failed are never `passed`."
  def line(%ExUnit.Test{} = test) do
    %{
      "file" => Path.relative_to_cwd(to_string(test.tags[:file])),
      "module" => inspect(test.module),
      "name" => to_string(test.name),
      "state" => state(test.state),
      "microseconds" => test.time
    }
  end

  defp state(nil), do: "passed"
  defp state({:failed, _}), do: "failed"
  defp state({:skipped, _}), do: "skipped"
  defp state({:excluded, _}), do: "excluded"
  defp state({:invalid, _}), do: "invalid"
  defp state(_), do: "failed"
end
