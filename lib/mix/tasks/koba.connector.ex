defmodule Mix.Tasks.Koba.Connector do
  @shortdoc "Connects this computer to a Koba server"

  @moduledoc """
  Connects this computer to a Koba server, which then shows its clones, worktrees, and Rex server.

      mix koba.connector --add
      mix koba.connector

  The first command asks for the code of the page Computers, and ends. The second one works until
  somebody stops it. The file `~/.koba/connector.json` has the address of the server and the folders
  that it can see. See `README.md`.

  The task starts no page, no database, and no other process of Koba, and it listens on no port.
  """
  use Mix.Task

  alias Koba.Connector

  @impl true
  def run(arguments) do
    add? =
      case OptionParser.parse(arguments, strict: [add: :boolean]) do
        {options, [], []} ->
          options[:add] == true

        # The value can be a code, so the text does not repeat it.
        _ ->
          Mix.raise(
            "Use mix koba.connector or mix koba.connector --add. A code is not an option."
          )
      end

    Mix.Task.run("app.config")
    close_ports()
    {:ok, _} = Application.ensure_all_started([:websockex, :jason])

    if add?, do: add(), else: work()
  end

  # Mix listens on a port of 127.0.0.1 for other Mix commands of the same project.
  defp close_ports do
    for child <- [Mix.PubSub, Mix.Sync.PubSub],
        do: Supervisor.terminate_child(Mix.Supervisor, child)
  end

  defp add do
    case with({:ok, code} <- code(), do: Connector.add(code)) do
      :ok ->
        Mix.shell().info(
          "\nThis computer is added. Start it now: mise exec -- mix koba.connector"
        )

      {:error, text} ->
        Mix.raise(text)
    end
  end

  # In the raw mode, a terminal does not show the code. Without a terminal, for example with a pipe, the
  # mode does not change, and that is not an error. A terminal that cannot change the mode shows the
  # code, and the command says so before it asks (#73).
  defp code do
    terminal? = terminal?()
    mode = if terminal?, do: :shell.start_interactive({:noshell, :raw}), else: :no_terminal
    Mix.shell().info(question(terminal?, mode, System.get_env("TERM")))
    result = characters("")
    if terminal?, do: :shell.start_interactive({:noshell, :cooked})
    result
  end

  @doc """
  The text before the command asks for the code. `terminal?` says if the input is a terminal, `mode` is
  the result of the change to the raw mode, and `term` is the value of `TERM`.
  """
  def question(false, _mode, _term), do: "The code of the page Computers:"

  def question(true, :ok, term) when term not in [nil, "", "dumb"],
    do: "The code of the page Computers (the terminal does not show it):"

  def question(true, _mode, _term) do
    "This terminal cannot hide the text, so it SHOWS the code while you type it. " <>
      "Make sure that nobody sees the screen, and clear it afterward.\n" <>
      "The code of the page Computers:"
  end

  defp terminal? do
    case :io.getopts(:standard_io) do
      options when is_list(options) -> Keyword.get(options, :stdin, false) == true
      _error -> false
    end
  end

  defp characters(code) do
    case IO.getn("", 1) do
      # Ctrl+C, when it comes as a character, for example from a pipe. In a terminal, Erlang gets it first
      # and shows its own menu, and a second one ends the command.
      <<3>> -> {:error, "Stopped with Ctrl+C. No computer is added, and nothing was sent."}
      stop when stop in ["\r", "\n", <<4>>] -> {:ok, code}
      delete when delete in ["\d", "\b"] -> code |> String.slice(0..-2//1) |> characters()
      character when is_binary(character) -> characters(code <> character)
      _end -> {:ok, code}
    end
  end

  defp work do
    with {:ok, connector} <- Connector.start() do
      monitor = Process.monitor(connector)

      receive do
        {:DOWN, ^monitor, :process, _pid, {:shutdown, "" <> text}} -> Mix.raise(text)
        {:DOWN, ^monitor, :process, _pid, _reason} -> Mix.raise("The connector has an error.")
      end
    else
      {:error, {:shutdown, text}} -> Mix.raise(text)
    end
  end
end
