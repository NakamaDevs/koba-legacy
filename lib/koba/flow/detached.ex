defmodule Koba.Flow.Detached do
  @moduledoc """
  The program of a headless attempt, in a process that goes on without Koba. A new Koba finds it by its
  folder. `priv/work/detach.pl` keeps the program. See `docs/specs/k48-durable-steps.md`.

  An attempt can start more than one program, for example to ask for a missing handoff. Each one has its
  own folder, with a number and a word that says why it started.
  """

  alias Koba.{Command, Work}

  # detach.pl gives this status when the program has no result.
  @lost 3
  # Seconds for the keeper of the program to end it.
  @patience 20

  @doc "Starts a program, and waits for its end. Gives its output and its status, or `:lost`."
  def run(run, attempt, word, command, timeout) do
    number = run |> folders(attempt) |> length() |> Kernel.+(1)
    name = "#{number |> to_string() |> String.pad_leading(3, "0")}-#{word}"
    folder = Path.join(root(run, attempt), name)
    File.mkdir_p!(folder)
    runner = Application.app_dir(:koba, "priv/run.pl")
    result(["run", folder, runner, to_string(timeout)] ++ command, folder, timeout)
  end

  @doc "Waits for a program that another Koba started."
  def attach(folder, timeout), do: result(["wait", folder], folder, timeout)

  @doc """
  The folder of the newest program of an attempt that started, or nil. A program that did not start until
  now never starts after this.
  """
  def last(run, attempt) do
    run |> folders(attempt) |> Enum.reverse() |> Enum.find(&(call(["seal", &1]) == 0))
  end

  @doc "If the attempt started a program for this reason."
  def started?(run, attempt, word),
    do: Enum.any?(folders(run, attempt), &(String.ends_with?(&1, "-" <> word) and claimed?(&1)))

  @doc "Ends the programs of an attempt, with their children."
  def stop(run, attempt) do
    if run |> folders(attempt) |> Enum.map(&call(["stop", &1])) |> Enum.all?(&(&1 == 0)),
      do: :ok,
      else: {:error, "Koba could not end the program of step #{attempt.step}"}
  end

  defp claimed?(folder), do: File.exists?(Path.join(folder, "claim"))

  defp root(run, attempt),
    do: Path.join([Work.home(), ".koba/runs", run.id, attempt.id, "process"])

  # In the order of their start.
  defp folders(run, attempt) do
    root = root(run, attempt)

    case File.ls(root) do
      {:ok, names} -> names |> Enum.sort() |> Enum.map(&Path.join(root, &1))
      _ -> []
    end
  end

  defp result(arguments, folder, timeout) do
    options = [timeout: timeout + 60, env: Work.environment()]

    case Command.run(["perl", script() | arguments], options) do
      {output, 0} -> {output, status(folder)}
      {_, @lost} -> :lost
      # Only the wait ended, for example at its limit. The program has its own limit.
      {_, 124} -> attach(folder, timeout)
      {output, status} -> raise "detach.pl ended with status #{status}. #{output}"
    end
  end

  defp status(folder),
    do: folder |> Path.join("status") |> File.read!() |> String.trim() |> String.to_integer()

  defp call(arguments) do
    {_, status} = Command.run(["perl", script() | arguments], timeout: @patience)
    status
  end

  defp script, do: Application.app_dir(:koba, "priv/work/detach.pl")
end
