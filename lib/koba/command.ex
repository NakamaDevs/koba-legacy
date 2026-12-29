defmodule Koba.Command do
  @moduledoc """
  Runs a program with a time limit and with a short list of variables.

  The program ends when its limit passes, when the process that called it ends, and when
  Koba ends. It gets no key of Koba, because only the variables in `@keep` go to it.
  """

  alias Koba.{Program, ServerMode}

  @keep ~w(HOME USER LOGNAME SHELL PATH LANG LC_ALL TMPDIR TERM)
  @limit 200_000

  @doc "The names of the variables that a program gets."
  def kept, do: @keep

  @doc """
  Gives the output and the exit status. 124 means that the time limit passed, and 126 that this Koba is on a
  server and starts no program.

  `:progress` is a function that gets the output so far, at most every 2 seconds.

  Options: `:cd`, `:timeout` in seconds, `:env` with more variables (its `PATH` also finds the program),
  `:input` with the path of a file, `:chunk` with a function for each output chunk, and `:longest` with the bytes that a long output keeps at least.
  """
  def run([program | arguments], options \\ []) do
    {output, status} = bytes([program | arguments], options)
    {String.replace_invalid(output), status}
  end

  @doc "Read binary output without text conversion. The caller must first check the size."
  def bytes([program | arguments], options) do
    executable = find(program, options[:env] || [])

    if executable && !ServerMode.on?() do
      port =
        Program.open({:spawn_executable, System.find_executable("perl")}, [
          :binary,
          :exit_status,
          args:
            [
              Application.app_dir(:koba, "priv/run.pl"),
              to_string(options[:timeout] || 60),
              options[:input] || "/dev/null",
              executable
            ] ++ arguments,
          cd: options[:cd] || System.tmp_dir!(),
          env: environment(options[:env] || [])
        ])

      collect(port, "", options[:progress], options[:chunk], now(), options[:longest] || @limit)
    else
      if ServerMode.on?(),
        do: {ServerMode.text(), 126},
        else: {"#{program} is not installed", 127}
    end
  end

  # The program must be the same one that it is for the other programs with these variables.
  defp find(program, env) do
    path = Map.new(env)["PATH"]
    found = path && :os.find_executable(to_charlist(program), to_charlist(path))
    found = if found, do: to_string(found), else: System.find_executable(program)
    # In a pilot, an outside program is only its script of the simulator. See `Koba.Outside`.
    if found && Koba.Outside.program?(found), do: found
  end

  defp environment(more) do
    more = Map.new(more)

    removed =
      for {name, _} <- System.get_env(), name not in @keep, !is_map_key(more, name) do
        {String.to_charlist(name), false}
      end

    removed ++
      for {name, value} <- more, do: {String.to_charlist(name), String.to_charlist(value)}
  end

  defp now, do: System.monotonic_time(:millisecond)

  # The end of the output has the result, so a long output loses its start.
  defp collect(port, output, progress, chunk, last, longest) do
    receive do
      {^port, {:data, data}} ->
        if chunk, do: chunk.(String.replace_invalid(data))
        output = output <> data
        size = byte_size(output)

        output =
          if size > 2 * longest,
            do: binary_part(output, size - longest, longest),
            else: output

        if progress && now() - last >= 2_000 do
          progress.(String.replace_invalid(output))
          collect(port, output, progress, chunk, now(), longest)
        else
          collect(port, output, progress, chunk, last, longest)
        end

      {^port, {:exit_status, status}} ->
        {output, status}
    end
  end
end
