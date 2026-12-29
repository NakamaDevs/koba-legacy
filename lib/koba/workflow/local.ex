defmodule Koba.Workflow.Local do
  @moduledoc """
  The fixed Koba profile for the checkout that built this module.
  The caller cannot select a directory, a file, a command or arguments.
  Only digests and the outcome of each check go into the workflow.
  """

  alias Koba.{Program, ServerMode, Workflow}
  alias Koba.Workflow.Projection

  @root Path.expand("../../..", __DIR__)
  @repo "NakamaDevs/koba"
  @format ~w(lib/koba/workflow.ex lib/koba/workflow/agent.ex lib/koba/workflow/local.ex
             lib/koba/workflow/continuation.ex test/koba/workflow_continuation_test.exs
             lib/koba/workflow/dispatch.ex lib/koba/workflow/worker.ex test/koba/workflow_faults_test.exs
             lib/koba/workflow/observation.ex test/koba/workflow_observation_test.exs
             lib/koba/workflow/plan.ex lib/koba/workflow/projection.ex lib/koba/workflow/scheduler.ex
             lib/koba/workflow/sdlc.ex lib/mix/tasks/koba.workflow.ex test/koba/workflow_test.exs
             test/koba/workflow_local_test.exs test/koba/workflow_sdlc_test.exs)
  @diff ~w(lib/koba/work/handoff.ex lib/koba/work/server.ex lib/koba/flow/turn.ex lib/koba/program.ex)
  @spec_file "docs/specs/k65-local-workflows.md"
  @tests ~w(test/koba/workflow_test.exs test/koba/workflow_local_test.exs test/koba/workflow_observation_test.exs
            test/koba/workflow_faults_test.exs)
  @files @diff ++ @format ++ [@spec_file]
  @limit 128_000

  @doc "Read a small, fixed set of regular files. Do not follow links out of the checkout."
  def capture do
    with false <- ServerMode.on?(),
         {@root, 0} <- git(~w(rev-parse --show-toplevel)),
         {head, 0} <- git(~w(rev-parse --verify HEAD)),
         true <- head =~ ~r/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/,
         {:ok, files} <- read_files() do
      {:ok, %{head: head, files: files}}
    else
      true -> {:error, :server_mode}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :unknown_checkout}
    end
  end

  defp read_files do
    Enum.reduce_while(@files, {:ok, %{}}, fn path, {:ok, files} ->
      file = Path.join(@root, path)

      with true <- regular_path?(path),
           {:ok, %File.Stat{type: :regular, size: size}} when size <= @limit <- File.lstat(file),
           {:ok, text} <- File.read(file),
           true <- byte_size(text) <= @limit and String.valid?(text) do
        {:cont, {:ok, Map.put(files, path, text)}}
      else
        _ -> {:halt, {:error, :missing_input}}
      end
    end)
  end

  defp regular_path?(path) do
    path
    |> Path.split()
    |> Enum.drop(-1)
    |> Enum.reduce_while(@root, fn part, parent ->
      directory = Path.join(parent, part)

      case File.lstat(directory) do
        {:ok, %File.Stat{type: :directory}} -> {:cont, directory}
        _ -> {:halt, false}
      end
    end) != false
  end

  defp git(arguments) do
    options = [
      stderr_to_stdout: true,
      env: [
        {"GIT_DIR", nil},
        {"GIT_WORK_TREE", nil},
        {"GIT_INDEX_FILE", nil},
        {"GIT_EXTERNAL_DIFF", nil},
        {"GIT_OPTIONAL_LOCKS", "0"},
        {"GIT_NO_LAZY_FETCH", "1"}
      ]
    ]

    {text, status} = Program.cmd("git", ["--no-optional-locks", "-C", @root | arguments], options)
    {String.trim_trailing(text), status}
  end

  @doc "Build the fixed profile from the captured inputs. Do not store the file contents."
  def plan(inputs, number \\ nil)

  def plan(%{head: head, files: files}, ticket) do
    if Enum.all?(@files, &Map.has_key?(files, &1)) do
      number = ticket || "K65-" <> binary_part(Projection.digest(@root), 0, 12)

      steps =
        for {name, paths} <- [
              {"diff", @diff},
              {"format", @format},
              {"criteria", [@spec_file | @tests]}
            ] do
          %{
            "id" => name,
            "repo" => @repo,
            "kind" => "local",
            "needs" => [],
            "criteria" => [name],
            "input" => Projection.digest({head, Map.take(files, paths)})
          }
        end

      join = %{
        "id" => "join",
        "repo" => @repo,
        "kind" => "join",
        "needs" => ~w(diff format criteria),
        "criteria" => ["join"]
      }

      %{
        "id" => Workflow.id(@repo, number),
        "revision" => 1,
        "profile" => "koba",
        "scope" => "Check this checkout of Koba.",
        "exclusions" => ["External delivery"],
        "issue" => %{"repo" => @repo, "number" => number, "title" => "Check the local workflow."},
        "tree" => %{@repo => head},
        "targets" => %{@repo => "local"},
        "questions" => %{},
        "holds" => %{},
        "acceptance" => %{
          "diff" => "The selected Git diff has no whitespace errors.",
          "format" => "The workflow files have Elixir format.",
          "criteria" => "Each K65 criterion has a test.",
          "join" => "All checks pass."
        },
        "done" => ~w(diff format criteria join),
        "steps" => steps ++ [join],
        "workers" => 2,
        "timeout_ms" => 5_000
      }
    else
      {:error, :missing_input}
    end
  end

  @doc "Check the current inputs against a saved plan or a projection."
  def verify(%{"profile" => "koba"} = snapshot) do
    with {:ok, captured} <- capture() do
      number = snapshot["issue"]["number"]
      expected = plan(captured, if(is_integer(number), do: number))
      selected = Enum.map(snapshot["steps"], &Map.take(&1, ~w(id repo kind needs criteria input)))

      actual =
        snapshot
        |> Map.drop(["status", "wake_at"])
        |> Map.put("steps", selected)
        |> Map.put("revision", 1)

      if expected == actual, do: :ok, else: {:error, :changed_input}
    end
  end

  def verify(_), do: :ok

  def check("diff") do
    case git(~w(diff --no-ext-diff --no-textconv --check HEAD --) ++ @diff) do
      {"", 0} -> :ok
      _ -> {:error, :diff}
    end
  end

  def check("format") do
    with {:ok, files} <- read_files() do
      if Enum.all?(@format, &(format(files[&1]) == :ok)), do: :ok, else: {:error, :format}
    end
  end

  def check("criteria") do
    with {:ok, files} <- read_files() do
      criteria(files[@spec_file], Enum.map_join(@tests, "\n", &files[&1]))
    end
  end

  def format(text) do
    formatted = text |> Code.format_string!() |> IO.iodata_to_binary()
    if formatted <> "\n" == text, do: :ok, else: {:error, :format}
  rescue
    _ -> {:error, :format}
  end

  def criteria(spec, tests) do
    required = Regex.scan(~r/^Scenario: (K65-AC[0-9]+)\b/m, spec, capture: :all_but_first)
    checked = Regex.scan(~r/^\s*test "(K65-AC[0-9]+)\b/m, tests, capture: :all_but_first)

    if required != [] and Enum.all?(required, &(&1 in checked)),
      do: :ok,
      else: {:error, :criteria}
  end
end
