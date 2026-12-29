defmodule Koba.Connector do
  @moduledoc """
  The small Koba on another computer. It connects out to the server, sends the state of the folders in
  `~/.koba/connector.json`, and answers only the messages of `Koba.Computers.Message`. See
  `docs/specs/k34-many-computers.md`. `mix koba.connector` starts it.

  The process ends with `{:shutdown, text}`, and the text is for the owner. It keeps no key in its state.
  """
  use GenServer, restart: :temporary

  require Logger

  alias Koba.Computers
  alias Koba.Computers.Message
  alias Koba.Connector.{Client, Key, Settings, State, Work}

  # In milliseconds. `beat` is the time between two signs of life, and `answer` the time for an answer.
  @times %{
    waits: [1_000, 2_000, 4_000, 8_000, 16_000, 30_000],
    beat: 15_000,
    answer: 10_000,
    every: 300_000,
    # The limits of a complete read, of one clone in it, and of one command of Git.
    read: 240_000,
    clone: 120_000,
    git: 30_000
  }
  # A server that asks for more clones than this during one read gets the complete state.
  @waiting 100

  @unknown "The server does not know this computer. Add it again: mise exec -- mix koba.connector --add"
  @unknown_code "The server does not know this code. A code works one time, for 10 minutes. " <>
                  "Make a new one on the page Computers."

  # Add

  @doc """
  Adds this computer with a code. The new key replaces an earlier one only when the server accepted it.
  The options are the same as for `start_link/1`.
  """
  def add(code, options \\ []) do
    # The connection is linked to its owner, and the caller does not have to know that.
    Task.await(Task.async(fn -> add_here(code, options(options)) end), :infinity)
  end

  defp add_here(code, options) do
    Process.flag(:trap_exit, true)
    code = code |> String.replace(~r/[\s-]/, "") |> String.upcase()

    with {:ok, %{server: server}} <- Settings.read(options.home),
         {:code, true} <- {:code, code =~ ~r/\A[A-Z2-7]{16}\z/},
         {:ok, key} <- Key.new(options.home) do
      result =
        case send_hash(server, code, Computers.hash(key), options) do
          :lost -> try_key(server, key, options, options.times.waits)
          result -> result
        end

      if result == :ok, do: Key.accept(options.home), else: forget(result, options.home)
    else
      {:code, false} -> {:error, "A code has 16 letters and digits, such as ABCD-EFGH-2345-MNOP."}
      error -> error
    end
  end

  defp forget(result, home) do
    Key.forget(home)
    result
  end

  defp send_hash(server, code, hash, options) do
    case Client.start_link(server, code, options.cacerts) do
      {:ok, client} ->
        with :ok <- request(client, "1", "phx_join", %{}, options),
             :ok <- request(client, "2", "add", %{key_hash: hash}, options) do
          Client.stop(client)
          :ok
        else
          :refused -> {:error, @unknown_code}
          :lost -> :lost
        end

      {:error, :unknown} ->
        {:error, @unknown_code}

      error ->
        error
    end
  end

  defp request(client, ref, name, fields, options) do
    Client.send_text(client, Jason.encode!(["1", ref, "computer", name, fields]))
    answer(client, ref, options.times.answer)
  end

  defp answer(client, ref, time) do
    receive do
      {:frame, ^client, text} when is_binary(text) ->
        case Jason.decode(text) do
          {:ok, [_, ^ref, _, "phx_reply", %{"status" => "ok"}]} -> :ok
          {:ok, [_, ^ref, _, "phx_reply", _]} -> :refused
          _ -> answer(client, ref, time)
        end

      {:closed, ^client} ->
        :lost
    after
      time -> :lost
    end
  end

  # The server can have the new key when its answer is lost.
  defp try_key(_server, _key, _options, []) do
    {:error,
     "The connection ended before the server answered. If the page Computers shows this computer, " <>
       "remove it there. Then make a new code."}
  end

  defp try_key(server, key, options, [wait | waits]) do
    case Client.start_link(server, key, options.cacerts) do
      {:ok, client} ->
        Client.stop(client)
        :ok

      {:error, :unknown} ->
        {:error, @unknown_code}

      {:error, _text} ->
        Process.sleep(wait)
        try_key(server, key, options, waits)
    end
  end

  # Work

  @doc """
  Options, all for a test: `:home`, `:program` for the state of the Rex server, `:times`, and `:cacerts`.
  """
  def start_link(options \\ []), do: GenServer.start_link(__MODULE__, options(options))

  @doc "The same without a link, so that the caller can show the text of the end."
  def start(options \\ []), do: GenServer.start(__MODULE__, options(options))

  defp options(options) do
    %{
      home: options[:home] || Koba.Work.home(),
      program: options[:program] || Application.get_env(:koba, :rex, "rex"),
      cacerts: options[:cacerts],
      times: Map.merge(@times, options[:times] || %{})
    }
  end

  @impl true
  def init(options) do
    Process.flag(:trap_exit, true)

    with {:ok, settings} <- Settings.read(options.home),
         {:ok, _key} <- Key.read(options.home) do
      for %{path: path} <- settings.folders,
          not File.dir?(path),
          do: Logger.warning("The folder #{path} of connector.json is missing.")

      # A wrong name would skip nothing.
      for %{path: path, skip: skip} <- settings.folders,
          name <- skip,
          not File.exists?(Path.join(path, name)),
          do: Logger.warning("The folder #{name} in skip of connector.json is missing.")

      Process.send_after(self(), :tick, options.times.every)

      # The steps that the server asks for. They do not need the connection. See `Koba.Connector.Work`.
      {:ok, work} = Work.start_link(options.home, self())

      state = %{
        work: work,
        server: settings.server,
        client: nil,
        joined: false,
        # The number of the last message, and what each message without an answer was.
        ref: 0,
        sent: %{},
        tries: 0,
        problem: nil,
        read_retry: nil,
        last_recovery: nil,
        # The read that works now, and the ones after it with the identifier of their last request.
        reading: nil,
        waiting: %{}
      }

      {:ok, Map.merge(options, state), {:continue, :connect}}
    else
      {:error, text} -> {:stop, {:shutdown, text}}
    end
  end

  @impl true
  def handle_continue(:connect, state), do: connect(state)

  @impl true
  def handle_info(:connect, %{client: nil} = state), do: connect(state)

  def handle_info({:frame, client, text}, %{client: client} = state), do: frame(text, state)

  def handle_info({:closed, client}, %{client: client} = state),
    do: {:noreply, down(state, "The connection to the server ended.")}

  # A killed socket cannot send its final frame. Ignore late exits from old clients.
  def handle_info({:EXIT, client, _reason}, %{client: client} = state),
    do: {:noreply, down(state, "The connection to the server ended.")}

  def handle_info({:beat, client}, %{client: client} = state) do
    Process.send_after(self(), {:beat, client}, state.times.beat)
    {:noreply, push(state, :beat, "phoenix", "heartbeat", %{})}
  end

  def handle_info({:check, client, ref}, %{client: client} = state) do
    if is_map_key(state.sent, to_string(ref)),
      do: {:noreply, down(state, "The server does not answer.")},
      else: {:noreply, state}
  end

  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, state.times.every)
    {:noreply, if(state.joined, do: read(%{state | read_retry: nil}, :all, nil), else: state)}
  end

  def handle_info({:retry_read, client, ref}, %{client: client, read_retry: ref} = state) do
    {:noreply, read(%{state | read_retry: :spent}, :all, nil)}
  end

  def handle_info({ref, result}, %{reading: {%{ref: ref}, id}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, %{state | reading: nil} |> give(result, id) |> next()}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{reading: {%{ref: ref}, id}} = state),
    do: failed(state, id, "A read of the folders failed.")

  # The end of the task also ends its commands of Git.
  def handle_info({:limit, ref}, %{reading: {%{ref: ref} = task, id}} = state) do
    Task.shutdown(task, :brutal_kill)
    failed(state, id, "A read of the folders took too long, so it ended without a state.")
  end

  # A step tells its state or its result. Without a connection, the result waits on this computer, and
  # `Koba.Connector.Work` sends it again.
  def handle_info({:work, name, fields}, %{joined: true} = state)
      when name in ~w(step result refused),
      do: {:noreply, push(state, :work, "computer", name, fields)}

  # A message of a connection that ended, or the end of a read.
  def handle_info(_message, state), do: {:noreply, state}

  defp failed(state, id, text) do
    Logger.error(text)
    state = %{state | reading: nil} |> give({:error, "read_failed"}, id) |> next()

    # Retry only the automatic inventory. An explicit request gets one answer.
    if state.joined and is_nil(id) and is_nil(state.read_retry) do
      ref = make_ref()
      Process.send_after(self(), {:retry_read, state.client, ref}, hd(state.times.waits))
      {:noreply, %{state | read_retry: ref}}
    else
      {:noreply, state}
    end
  end

  @impl true
  def terminate(_reason, state), do: if(state.client, do: Client.stop(state.client))

  # The connection

  defp connect(state) do
    # With an error in the file, the last good address stays.
    state =
      case Settings.read(state.home) do
        {:ok, %{server: server}} -> %{state | server: server}
        _ -> state
      end

    with {:ok, key} <- Key.read(state.home),
         {:ok, client} <- Client.start_link(state.server, key, state.cacerts) do
      Process.send_after(self(), {:beat, client}, state.times.beat)

      {:noreply,
       push(%{state | client: client, ref: 0, sent: %{}}, :join, "computer", "phx_join", %{})}
    else
      {:error, :unknown} -> {:stop, {:shutdown, @unknown}, state}
      {:error, text} -> if key?(state), do: {:noreply, down(state, text)}, else: stop(text, state)
    end
  end

  # A key that another user can read now also ends the connector.
  defp key?(state), do: match?({:ok, _}, Key.read(state.home))
  defp stop(text, state), do: {:stop, {:shutdown, text}, state}

  defp down(state, problem) do
    if state.client, do: Client.stop(state.client)
    if state.reading, do: Task.shutdown(elem(state.reading, 0), :brutal_kill)
    # The same problem is one line in the log, and not one for each try.
    if problem != state.problem, do: Logger.warning(problem <> " The connector tries again.")
    wait = Enum.at(state.times.waits, state.tries) || List.last(state.times.waits)
    Process.send_after(self(), :connect, wait)

    %{
      state
      | client: nil,
        joined: false,
        sent: %{},
        tries: state.tries + 1,
        problem: problem,
        reading: nil,
        waiting: %{},
        read_retry: nil
    }
  end

  defp push(state, kind, topic, name, fields) do
    ref = state.ref + 1
    text = Jason.encode!(["1", to_string(ref), topic, name, fields])
    Client.send_text(state.client, text)
    # A heartbeat can succeed even when the join or a state reply was lost.
    Process.send_after(self(), {:check, state.client, ref}, state.times.answer)
    %{state | ref: ref, sent: Map.put(state.sent, to_string(ref), kind)}
  end

  # The messages

  defp frame(text, state) do
    with true <- is_binary(text) and byte_size(text) <= Message.longest_from_server(),
         {:ok, [_join, ref, topic, name, fields]} <- Jason.decode(text) do
      message(name, topic, ref, fields, state)
    else
      _ -> {:noreply, refuse(state, nil, "wrong_message")}
    end
  end

  defp message("phx_reply", _topic, ref, fields, state) do
    {kind, sent} = Map.pop(state.sent, ref)
    ok? = match?(%{"status" => "ok"}, fields)
    {:noreply, reply(kind, ok?, %{state | sent: sent})}
  end

  defp message(name, "computer", _ref, _fields, state) when name in ~w(phx_error phx_close),
    do: {:noreply, down(state, "The connection to the server ended.")}

  defp message(name, "computer", _ref, fields, state) do
    case Message.from_server(name, fields) do
      {:ok, {:read, id}} -> {:noreply, read(state, :all, id)}
      {:ok, {:read_folder, id, folder}} -> {:noreply, read(state, {:folder, folder}, id)}
      {:ok, :replaced} -> stop("Another connector uses the key of this computer now.", state)
      {:ok, work} -> {:noreply, work(work, state)}
      {:error, id, reason} -> {:noreply, refuse(state, id, reason)}
    end
  end

  defp message(_name, _topic, _ref, _fields, state),
    do: {:noreply, refuse(state, nil, "unknown_message")}

  # The messages of part 2. Each one names a step, and none is a command.
  defp work({:start_step, id, fields}, state),
    do: tap(state, fn _ -> Work.start(state.work, id, fields) end)

  defp work({:follow_step, id}, state), do: tap(state, fn _ -> Work.follow(state.work, id) end)
  defp work({:stop_step, id}, state), do: tap(state, fn _ -> Work.stop(state.work, id) end)

  defp work({:step_text, id, text}, state),
    do: tap(state, fn _ -> Work.text(state.work, id, text) end)

  defp work({:result_saved, result}, state),
    do: tap(state, fn _ -> Work.saved(state.work, result) end)

  defp reply(:join, true, state) do
    Logger.info("Connected to #{state.server}")
    # Each result that the server did not confirm goes to it again.
    Work.resend(state.work)
    read(%{state | joined: true}, :all, nil)
  end

  defp reply(:join, false, state), do: down(state, "The server refused this computer.")
  # Only a good state shows that the connection works. So a server with an error gets few tries.
  defp reply(:state, true, state) do
    recovery =
      cond do
        state.tries > 0 ->
          Logger.info("Inventory connection recovered after #{state.tries} failures.")
          %{kind: :connection, failures: state.tries, at: DateTime.utc_now()}

        state.read_retry == :spent ->
          Logger.info("Inventory read recovered after a retry.")
          %{kind: :read, failures: 1, at: DateTime.utc_now()}

        true ->
          state.last_recovery
      end

    %{state | tries: 0, problem: nil, read_retry: nil, last_recovery: recovery}
  end

  defp reply(:state, false, state) do
    Logger.warning(
      "The server refused the state of this computer. Do both have the same version?"
    )

    state
  end

  defp reply(_kind, _ok?, state), do: state

  defp refuse(state, id, reason),
    do: push(state, :refused, "computer", "refused", %{id: id, reason: reason})

  # The reads: one at a time

  defp read(%{reading: nil} = state, what, id) do
    %{home: home, program: program, times: times} = state
    task = Task.async(fn -> look(what, home, program, times) end)
    Process.send_after(self(), {:limit, task.ref}, times.read)
    %{state | reading: {task, id}}
  end

  defp read(state, what, id) do
    what = if map_size(state.waiting) < @waiting, do: what, else: :all
    %{state | waiting: Map.update(state.waiting, what, id, &(id || &1))}
  end

  defp next(%{waiting: waiting} = state) when waiting == %{}, do: state

  defp next(state) do
    [{what, id} | _] = Map.to_list(state.waiting)
    read(%{state | waiting: Map.delete(state.waiting, what)}, what, id)
  end

  # The file can change at each time, so each read starts with it.
  defp look(what, home, program, limits) do
    case {Settings.read(home), what} do
      {{:ok, settings}, :all} ->
        {"state", State.all(settings, program, limits)}

      {{:ok, settings}, {:folder, name}} ->
        with {:ok, clone} <- State.folder(settings, name, limits),
             do: {"folder", %{"clone" => clone}}

      {{:error, text}, _} ->
        Logger.error(text)
        {:error, "file_error"}
    end
  end

  # The connection ended during the read. The next one starts with a new read.
  defp give(%{client: nil} = state, _result, _id), do: state
  defp give(state, {:error, reason}, id), do: refuse(state, id, reason)

  defp give(state, {name, fields}, id) do
    fields = Map.put(fields, "id", id)

    # The server also counts the frame around the fields, and the clones.
    if Message.fits?(fields["clones"] || []) and
         byte_size(Jason.encode!(fields)) + 200 < Message.longest_from_computer() do
      kind = if name == "state", do: :state, else: :folder
      push(state, kind, "computer", name, fields)
    else
      Logger.error("The state has too many clones for one message. Name fewer folders.")
      refuse(state, id, "file_error")
    end
  end
end
