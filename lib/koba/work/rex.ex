defmodule Koba.Work.Rex do
  @moduledoc """
  The Rex servers that this computer knows, and the sessions of the agents.

  A server is the label from `rex hosts`. Nil is the server of this computer.
  """

  alias Koba.Command

  @doc "The server of this computer, and then the other ones, with their state."
  def servers do
    [local(), hosts()]
    |> Enum.map(&Task.async/1)
    |> Task.await_many(60_000)
    |> List.flatten()
  end

  @doc "Only the server of this computer: `works`, `off`, or `not_installed`. This starts no server."
  def here(program \\ Application.get_env(:koba, :rex, "rex")) do
    case Command.run([program, "server", "status", "--autostart=false"], timeout: 30) do
      {_text, 0} -> "works"
      # `Koba.Command` gives this status when it does not find the program.
      {_text, 127} -> "not_installed"
      _ -> "off"
    end
  end

  defp local do
    fn ->
      case run(["server", "status", "--autostart=false"], nil) do
        {:ok, text} ->
          [
            %{
              label: nil,
              reachable?: true,
              address: match(text, ~r{^\s*https: (https://\S+)}m),
              detail: nil
            }
          ]

        {:error, message} ->
          [%{label: nil, reachable?: false, address: nil, detail: message}]
      end
    end
  end

  defp hosts do
    fn ->
      with {:ok, text} <- run(["hosts", "check", "--json"], nil),
           {:ok, %{"hosts" => hosts}} <- decode(text) do
        for host <- hosts do
          %{
            label: host["label"],
            reachable?: host["status"] == "reachable",
            address: host["endpoint"],
            detail: host["status"]
          }
        end
      else
        _ -> []
      end
    end
  end

  @doc "Starts the server of this computer, and puts it on the tailnet. The text can have a sign-in link."
  def start_server do
    with {:ok, _} <- run(["server", "start"], nil), do: run(["server", "tailscale", "on"], nil)
  end

  @doc "Starts a program in a new session, in the environment of the owner's shell."
  def new(server, label, command) do
    case new_checked(server, label, command) do
      {:unknown, message} -> {:error, message}
      result -> result
    end
  end

  @doc "Starts a session and distinguishes an unknown result from a failure before launch."
  def new_checked(server, label, command) do
    case new_location(server, label, command) do
      {:ok, session, _window, block} -> {:ok, session, block}
      error -> error
    end
  end

  @doc "The same launch with the complete location, including the initial window."
  def new_location(server, label, command) do
    label = Application.get_env(:koba, :session_prefix, "") <> label

    with {:ok, text} <-
           creation(["new", label, "--interactive", "--json", "--" | command], server),
         {:ok,
          %{
            "session_id" => session,
            "initial_windows" => [%{"window_id" => window, "block_ids" => [block]}]
          }} <-
           decode(text),
         true <- Enum.all?([session, window, block], &valid_id?/1) do
      {:ok, session, window, block}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      {:unknown, message} -> {:unknown, message}
      _ -> {:unknown, "Rex gave an answer that Koba does not know"}
    end
  end

  defp valid_id?(value),
    do: is_binary(value) and value =~ ~r/\A[A-Za-z0-9][A-Za-z0-9:_-]{0,159}\z/

  @doc "Starts a tab and distinguishes an unknown result from a failure before launch."
  def tab(run, label, tab, command) do
    words = ["--keep-open", "--interactive", "--json", "--" | command]

    with "" <> session <- run.session,
         {:ok, text} <-
           creation(["window", "new", "-s", session, tab, "--focus=false" | words], run.server),
         {:ok, %{"window_id" => window, "block_ids" => [block]}} <- decode(text),
         true <- Enum.all?([session, window, block], &valid_id?/1) do
      {:ok, session, window, block}
    else
      nil ->
        session(run, label, tab, words)

      {:unknown, message} ->
        if is_nil(Map.get(run, :rex_scope)) and missing_session_response?(message),
          do: session(run, label, tab, words),
          else: {:unknown, message}

      {:error, message} when is_binary(message) ->
        {:error, message}

      _ ->
        {:unknown, "Rex gave an answer that Koba does not know"}
    end
  end

  @doc """
  Starts a program in the tab of an older try of the same step, so the tab keeps its place and its ID.
  Rex has no command that starts a program in an ended block. So the new program starts below the old
  one, the old one closes, and the tab gets its new name. Only the caller knows that the old program
  ended, and that Koba made this tab.
  """
  def reuse(run, window, old, tab, command) do
    words = ["--split=below", "--keep-open", "--interactive", "--focus=false", "--json", "--"]

    with {:ok, text} <-
           creation(["run", "-s", run.session, "-b", old] ++ words ++ command, run.server),
         {:ok, %{} = made} <- decode(text),
         "" <> block <- made["block_id"] || List.first(made["block_ids"] || []),
         true <- valid_id?(block) do
      # The new program works now. An old pane that stays, or an old name, is not an error of the step.
      run(["block", "close", "-s", run.session, old], run.server)
      run(["window", "rename", "-s", run.session, window, tab], run.server)
      {:ok, run.session, made["window_id"] || window, block}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      {:unknown, message} -> {:unknown, message}
      _ -> {:unknown, "Rex gave an answer that Koba does not know"}
    end
  end

  @doc "All the text of a pane that Rex still has, for a copy before Koba replaces its program."
  def text(run, block) do
    run(["capture", "-s", run.session, "-b", block, "--trim"], run.server)
  end

  @doc "Closes one pane by its ID. A pane that is gone is closed."
  def close_block(run, block) do
    case run(["block", "close", "-s", run.session, block], run.server) do
      {:ok, _} -> :ok
      {:error, message} -> if message =~ "not found", do: :ok, else: {:error, message}
    end
  end

  @doc "Ends the session when it has no pane. It gives `:kept` when a pane of the owner is still there."
  def end_empty(run) do
    with {:ok, text} <- run(["block", "ls", "-s", run.session, "--json"], run.server),
         {:ok, %{"blocks" => blocks}} when is_list(blocks) <- decode(text) do
      if blocks == [], do: ok(run(["kill", run.session], run.server)), else: :kept
    else
      {:error, message} -> if no_session?(message), do: :ok, else: {:error, message}
      _ -> {:error, "Rex gave an answer that Koba does not know"}
    end
  end

  @doc """
  `:gone` when Rex says that it does not have the session of the run, `:there` when it has it, and `:unknown`
  when Rex does not answer. It only reads. A session that is gone has no pane, so each tab in it is closed.
  """
  def session(run) do
    case run(["block", "ls", "-s", run.session, "--json"], run.server) do
      {:ok, _} -> :there
      {:error, message} -> if no_session?(message), do: :gone, else: :unknown
    end
  end

  @doc "Writes a file below the home folder of the server. Rex copies it there."
  def write(server, path, text) do
    folder = Path.join(System.tmp_dir!(), "koba-rex-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)

    try do
      File.write!(folder <> "/file", text)
      ok(run(["cp", folder <> "/file", ":" <> path], server))
    after
      File.rm_rf!(folder)
    end
  end

  # Rex refuses a new tab in a full session. The owner must know what to do, in plain words.
  defp full(text) do
    if text =~ ~r/maximum of \d+ windows|limit reached/,
      do:
        "The Rex session of this ticket is full: Rex permits at most 64 tabs in one session. " <>
          "Close the tabs of this session that you do not need in the Rex app. Then send a message " <>
          "to the agent, and Koba starts the step again."
  end

  defp session(run, label, tab, words) do
    label = Application.get_env(:koba, :session_prefix, "") <> label

    with {:ok, text} <- creation(["new", label, "--window", tab | words], run.server),
         {:ok,
          %{
            "session_id" => session,
            "initial_windows" => [%{"window_id" => window, "block_ids" => [block]}]
          }} <- decode(text),
         true <- Enum.all?([session, window, block], &valid_id?/1) do
      {:ok, session, window, block}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      {:unknown, message} -> {:unknown, message}
      _ -> {:unknown, "Rex gave an answer that Koba does not know"}
    end
  end

  # A direct refusal before the server accepts a request is different from a lost reply.
  defp creation(arguments, server) do
    program = Application.get_env(:koba, :rex, "rex")
    server = if server, do: ["-S", server], else: []

    cond do
      Koba.ServerMode.on?() ->
        {:error, Koba.ServerMode.text()}

      System.find_executable(program) == nil ->
        {:error, "#{program} is not installed"}

      true ->
        case Command.run([program | server] ++ arguments, timeout: 30) do
          {text, 0} ->
            {:ok, text}

          {text, 1} when text in ["Error: no Rex server", "Error: no Rex server\n"] ->
            {:error, "Error: no Rex server"}

          {text, _} ->
            # A full session is a clear refusal: nothing started.
            if plain = full(text),
              do: {:error, plain},
              else: {:unknown, text |> String.trim() |> String.slice(0, 500)}
        end
    end
  end

  @doc "The tab with this name, :missing when absent, or :unknown when Rex cannot answer."
  def find_tab(run, tab) do
    with {:candidates, _} <- locate(run, tab), do: :unknown
  end

  @doc """
  The same, but `{:candidates, tabs}` when the name does not give one tab with one pane. This list is
  only for a person, because a name proves nothing.
  """
  def locate(%{session: nil}, _tab), do: :unknown

  def locate(run, tab) do
    with {:ok, windows} <- windows(run),
         true <- Enum.all?(windows, &is_map/1) do
      case Enum.filter(windows, &(&1["label"] == tab)) do
        [] -> :missing
        [%{"window_id" => window} = found] -> one(found, window, panes(run, window))
        found -> candidates(for %{"window_id" => window} <- found, do: {window, []})
      end
    else
      _ -> :unknown
    end
  end

  defp one(%{"focused_block_id" => block}, window, [block]), do: {window, block}
  defp one(_found, _window, []), do: :unknown
  defp one(_found, window, blocks), do: candidates([{window, blocks}])

  defp candidates(tabs) do
    case Enum.filter(tabs, fn {window, _} -> valid_id?(window) end) do
      [] -> :unknown
      tabs -> {:candidates, tabs}
    end
  end

  # An answer with an ID that Koba does not know gives no pane at all.
  defp panes(run, window) do
    with true <- valid_id?(window),
         {:ok, text} <-
           run(["block", "ls", "-s", run.session, "-w", window, "--json"], run.server),
         {:ok, %{"blocks" => blocks}} when is_list(blocks) <- decode(text),
         ids = for(block <- blocks, do: is_map(block) && block["block_id"]),
         true <- Enum.all?(ids, &valid_id?/1) do
      ids
    else
      _ -> []
    end
  end

  @doc "The IDs of the tabs that the session of the ticket has now, or `:unknown`."
  def open_tabs(run) do
    case windows(run) do
      {:ok, windows} -> {:ok, Enum.map(windows, & &1["window_id"])}
      :unknown -> :unknown
    end
  end

  @doc "Check the saved pane under its exact session and window. Never resolve by label."
  def confirm_pane(run, window, block) do
    with {:ok, windows} <- windows(run),
         true <- Enum.all?(windows, &is_map/1),
         [%{"window_id" => ^window}] <- Enum.filter(windows, &(&1["window_id"] == window)),
         {:ok, text} <-
           run(["block", "ls", "-s", run.session, "-w", window, "--json"], run.server),
         {:ok, %{"blocks" => blocks}} when is_list(blocks) <- decode(text),
         true <- Enum.all?(blocks, &is_map/1),
         [%{"block_id" => ^block}] <- Enum.filter(blocks, &(&1["block_id"] == block)) do
      :ok
    else
      _ ->
        {:error,
         "The saved Rex tab or pane is missing or unknown. Inspect Rex before you continue."}
    end
  end

  defp windows(run) do
    with {:ok, text} <- run(["window", "ls", "-s", run.session, "--json"], run.server),
         {:ok, %{"windows" => windows}} when is_list(windows) <- decode(text) do
      {:ok, windows}
    else
      _ -> :unknown
    end
  end

  def send_text(run, text) do
    with {:ok, _} <- run(["send", "-s", run.session, "-b", run.block, "--", text], run.server) do
      # A terminal program needs a moment to take a long text, before the key that sends it.
      Process.sleep(300)
      send_key(run, "enter")
    end
  end

  def send_key(run, key),
    do: ok(run(["send-key", "-s", run.session, "-b", run.block, key], run.server))

  @doc "The last lines of the terminal."
  def screen(run) do
    with {:ok, text} <-
           run(["capture", "-s", run.session, "-b", run.block, "--trim"], run.server) do
      {:ok, text |> String.split("\n") |> Enum.take(-45) |> Enum.join("\n")}
    end
  end

  @doc "`:yes`, `:no`, or `:unknown` when the server does not answer."
  def alive?(run) do
    case state(run) do
      state when state in [:ended, :gone] -> :no
      state -> state
    end
  end

  @doc "The same, but `:ended` when only the program ended, and `:gone` when its tab is closed."
  def state(run) do
    case run(["block", "call", "-s", run.session, "-b", run.block, "process"], run.server) do
      {:ok, text} ->
        case decode(text) do
          {:ok, %{"last_exit" => nil}} -> :yes
          {:ok, %{"last_exit" => _}} -> :ended
          _ -> :unknown
        end

      {:error, message} ->
        if message in [
             "Error: block target not found",
             "Error: block target \"#{run.block}\" not found",
             "Error: session target \"#{run.session}\" not found",
             "Error: session \"#{run.session}\" not found"
           ], do: :gone, else: :unknown
    end
  end

  @doc """
  Ends the program of a tab, and keeps the tab, so that the owner can read it. On another computer
  Koba has only the keys. When they do not help, it closes the tab.
  """
  def finish(run) do
    with nil <- run.server,
         {:ok, text} <- run(["block", "call", "-s", run.session, "-b", run.block, "process"], nil),
         {:ok, %{"last_exit" => nil, "child" => %{"pid" => pid}}} when is_integer(pid) <-
           decode(text) do
      Command.run(["perl", Application.app_dir(:koba, "priv/work/end.pl"), to_string(pid)])
    else
      # The first key stops the work of Claude Code, and the next two end it.
      _ -> for _ <- 1..3, do: with(:ok <- send_key(run, "ctrl+c"), do: Process.sleep(200))
    end

    if ended?(run, 10), do: :ok, else: close(run)
  end

  defp ended?(run, left) do
    cond do
      state(run) in [:ended, :gone] -> true
      left == 0 -> false
      true -> Process.sleep(300) && ended?(run, left - 1)
    end
  end

  @doc "Closes the terminal of the agent, and its session when the owner has nothing else in it."
  def close(run) do
    result = ok(run(["block", "close", "-s", run.session, run.block], run.server))

    with {:ok, text} <- run(["block", "ls", "-s", run.session, "--json"], run.server),
         {:ok, %{"blocks" => []}} <- decode(text),
         do: run(["kill", run.session], run.server)

    result
  end

  @doc """
  Shows the session in the Rex app of this computer, and first the pane of a step. `:closed` means
  that this pane is closed, and that the app shows only the session.
  """
  def show(run, block \\ nil) do
    with {:ok, text} <- run(["client", "ls", "--json"], run.server),
         {:ok, %{"clients" => clients}} <- decode(text),
         {:ok, app, here?} <- app(clients, run.server),
         shown when shown in [:ok, :closed] <- focus(run, block),
         {:ok, _} <-
           run(["-C", app, "do", "session.select", "session_id=#{run.session}"], run.server) do
      if here?, do: front()
      shown
    else
      {:error, message} when is_binary(message) -> {:error, reason(message, block)}
      _ -> {:error, "Rex gave an answer that Koba does not know"}
    end
  end

  defp focus(_run, nil), do: :ok

  defp focus(run, block) do
    case run(["block", "focus", "-s", run.session, block], run.server) do
      {:ok, _} ->
        :ok

      {:error, message} ->
        if message =~ "not found" and not no_session?(message),
          do: :closed,
          else: {:error, message}
    end
  end

  # The time limit passed.
  defp reason("", block) when block != nil, do: "Rex does not answer"

  defp reason(message, _block) do
    if no_session?(message), do: "The Rex session of this ticket is closed.", else: message
  end

  # Only the direct target error proves that `window new` did not find its session.
  defp missing_session_response?(message),
    do: message =~ ~r/\AError: session (?:target )?"[^"]*" not found\z/

  # The command names a missing session in two forms, and the app has a third one.
  defp no_session?(message),
    do: message =~ ~r/session (target )?"[^"]*" not found|SessionNotFound/

  # The action of Rex selects the session, but the app stays behind the browser.
  defp front do
    open = Application.get_env(:koba, :open, "open")
    Koba.Command.run([open, "-b", "com.superlogical.rex"], timeout: 5)
  end

  # More than one Rex app can be connected, also from another computer.
  defp app(clients, server) do
    apps =
      clients
      |> Enum.filter(&(&1["info"]["kind"] == "app" and &1["connection_state"] == "connected"))
      |> Enum.sort_by(& &1["connected_at"], :desc)

    # Only a program on the same computer connects through a socket file.
    here = Enum.find(apps, &(server == nil and &1["principal"]["transport"] == "unix"))
    named = Enum.find(apps, &(&1["info"]["label"] == computer_name()))

    case {here || named, apps} do
      {%{"client_id" => id}, _} -> {:ok, id, true}
      {nil, [%{"client_id" => id}]} -> {:ok, id, false}
      {nil, []} -> {:error, "Open the Rex app first. No Rex app is connected to this server."}
      {nil, _} -> {:error, "More than one Rex app is connected, and none is on this computer"}
    end
  end

  defp computer_name do
    case Koba.Command.run(["scutil", "--get", "ComputerName"], timeout: 5) do
      {name, 0} -> String.trim(name)
      _ -> nil
    end
  end

  @doc "The text of a file below the home folder of the server."
  def read(server, path) do
    folder = Path.join(System.tmp_dir!(), "koba-rex-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)

    try do
      with {:ok, _} <- run(["cp", ":" <> path, folder <> "/file"], server),
           do: File.read(folder <> "/file")
    after
      File.rm_rf!(folder)
    end
  end

  defp run(arguments, server) do
    program = Application.get_env(:koba, :rex, "rex")
    server = if server, do: ["-S", server], else: []

    case Command.run([program | server] ++ arguments, timeout: 30) do
      {text, 0} -> {:ok, text}
      {text, _} -> {:error, text |> String.trim() |> String.slice(0, 500)}
    end
  end

  defp decode(text) do
    # A warning can be before the JSON.
    text |> String.replace(~r/\A[^{]*/, "") |> Jason.decode()
  end

  defp ok({:ok, _}), do: :ok
  defp ok(error), do: error

  defp match(text, pattern), do: with([_, found] <- Regex.run(pattern, text), do: found)
end
