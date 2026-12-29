defmodule Koba.Work.CodexTransport do
  @moduledoc """
  A text-only Codex transport for a separately verified local isolation boundary.

  This module does not verify that boundary. It is not wired to K23 or profile
  dispatch. The caller must verify isolation before setting `:verified_text_only`.
  A lost start stays uncertain. Never replace it with a new thread automatically.
  """

  alias Koba.Command
  alias Koba.Work.{Handoff, Schema}

  @max_prompt 30_000
  @max_result 6_000
  @disabled ~w(apps shell_tool unified_exec computer_use browser_use code_mode_host)

  @doc "Run one bounded text turn. Resume only the supplied thread ID."
  def run(%{isolation: :verified_text_only} = request) do
    with true <- valid?(request),
         {:ok, dir} <- private_dir() do
      try do
        execute(request, dir)
      after
        File.rm_rf(dir)
      end
    else
      _ -> {:error, :invalid_request}
    end
  end

  def run(_), do: {:error, :unsafe_scope}

  defp valid?(request) do
    home = request[:home]
    path = request[:path]
    thread = request[:thread]

    is_binary(home) and Path.type(home) == :absolute and directory?(home) and
      is_binary(path) and Path.type(path) == :absolute and directory?(path) and
      is_binary(request[:prompt]) and byte_size(request.prompt) in 1..@max_prompt and
      is_integer(request[:step]) and request.step in 1..20 and
      is_function(request[:on_thread], 1) and
      (is_nil(thread) or match?({:ok, _}, Ecto.UUID.cast(thread)))
  end

  defp directory?(path), do: match?({:ok, %{type: :directory}}, File.lstat(path))

  defp private_dir do
    suffix = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
    dir = Path.join(System.tmp_dir!(), "koba-codex-#{suffix}")

    with :ok <- File.mkdir(dir), :ok <- File.chmod(dir, 0o700), do: {:ok, dir}
  end

  defp execute(request, dir) do
    input = Path.join(dir, "prompt")
    schema = Path.join(dir, "schema.json")
    output = Path.join(dir, "handoff.json")
    File.write!(input, request.prompt)
    File.write!(schema, Jason.encode!(Schema.of(request.step)))
    for path <- [input, schema], do: File.chmod!(path, 0o600)

    options =
      [
        "exec",
        "--ignore-user-config",
        "--sandbox",
        "read-only",
        "--skip-git-repo-check",
        "--json",
        "--output-schema",
        schema,
        "--output-last-message",
        output
      ] ++
        Enum.flat_map(@disabled, &["--disable", &1]) ++ ["-c", "mcp_servers={}"]

    action = if request[:thread], do: ["resume", request.thread, "-"], else: ["-"]
    key = {__MODULE__, make_ref()}
    Process.put(key, {"", nil, true})
    chunk = fn text -> save_thread(key, text, request) end

    {events, status} =
      try do
        Command.run(["codex"] ++ options ++ action,
          cd: dir,
          input: input,
          timeout: 120,
          chunk: chunk,
          env: [{"PATH", request.path}, {"CODEX_HOME", request.home}]
        )
      catch
        _, _ -> {"", 1}
      end

    {_buffer, saved, checkpoint_ok} = Process.delete(key)
    thread = thread(events)

    with 0 <- status,
         true <- checkpoint_ok and is_binary(thread) and saved == thread,
         true <- is_nil(request[:thread]) or request.thread == thread,
         true <- completed?(events),
         {:ok, %{type: :regular, size: size}} when size <= @max_result <- File.lstat(output),
         {:ok, text} <- File.read(output),
         {:ok, data} <- Jason.decode(text),
         {:ok, handoff} <- Handoff.check(data, request.step) do
      {:ok, %{thread: thread, handoff: handoff}}
    else
      _ -> {:error, {:uncertain, if(checkpoint_ok, do: saved, else: nil)}}
    end
  end

  defp save_thread(key, data, request) do
    {buffer, saved, ok} = Process.get(key)
    pieces = String.split(buffer <> data, "\n")
    rest = List.last(pieces)
    lines = Enum.drop(pieces, -1)

    {saved, ok} =
      Enum.reduce(lines, {saved, ok}, fn line, {known, valid} ->
        case Jason.decode(line) do
          {:ok, %{"type" => "thread.started", "thread_id" => id}} ->
            valid_id = match?({:ok, _}, Ecto.UUID.cast(id))

            same =
              (is_nil(known) or known == id) and
                (is_nil(request[:thread]) or request.thread == id)

            if valid and valid_id and same and is_nil(known) do
              result =
                try do
                  request.on_thread.(id)
                rescue
                  _ -> :error
                catch
                  _, _ -> :error
                end

              {id, result == :ok}
            else
              {known, valid and valid_id and same}
            end

          _ ->
            {known, valid}
        end
      end)

    Process.put(
      key,
      {if(byte_size(rest) <= 16_000, do: rest, else: ""), saved, ok and byte_size(rest) <= 16_000}
    )
  end

  defp events(text) do
    for line <- String.split(text, "\n", trim: true),
        {:ok, event} <- [Jason.decode(line)],
        is_map(event),
        do: event
  end

  defp thread(text) do
    ids =
      for %{"type" => "thread.started", "thread_id" => id} <- events(text),
          match?({:ok, _}, Ecto.UUID.cast(id)),
          uniq: true,
          do: id

    case ids do
      [id] -> id
      _ -> nil
    end
  end

  defp completed?(text), do: Enum.any?(events(text), &(&1["type"] == "turn.completed"))
end
