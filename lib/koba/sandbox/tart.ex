defmodule Koba.Sandbox.Tart do
  @moduledoc """
  The engine Tart: one Linux virtual machine of Apple Virtualization for each environment, on a Mac with
  Apple Silicon. Each machine has its own kernel, its own ports, and its own disk. The disk is a
  copy-on-write clone of the image, so a new machine needs only the space of its changes.

  The image is `config :koba, :machine_image`. It must have the Tart Guest Agent, because Koba runs each
  command with `tart exec`. Koba mounts no folder of the owner in the guest, so a command there reads no key
  of the owner.

  Limits that this engine has:

  - Tart can suspend only a macOS guest. So `sleep/1` stops the Linux guest. The disk stays, and the memory
    and the processor time are free. `wake/1` starts it again, and the programs of the guest start again
    from the disk. They do not go on.
  - The network of the guest has no list of permitted hosts. Softnet of Tart can give one, and Koba does not
    use it yet.
  - The machine runs outside Koba, so it stays after a restart of Koba. `list/0` finds it again.

  A test gives its own function in `config :koba, :tart_runner`, so no test starts a machine.
  """
  @behaviour Koba.Sandbox.Engine

  alias Koba.{Command, Work}
  alias Koba.Sandbox.Engine

  @image "ghcr.io/cirruslabs/ubuntu:latest"
  # Seconds until a new guest runs its first command.
  @boot 120

  # A new session, so the machine stays when the command of Koba ends.
  @detach ~S"""
  my $log = shift;
  fork and exit;
  POSIX::setsid();
  open STDIN, "<", "/dev/null";
  open STDOUT, ">>", $log;
  open STDERR, ">&STDOUT";
  exec @ARGV;
  """

  @impl true
  def name, do: "tart"

  @impl true
  def installed? do
    case Application.get_env(:koba, :tart_installed) do
      nil -> System.find_executable("tart") != nil
      value -> value == true
    end
  end

  def image, do: Application.get_env(:koba, :machine_image, @image)

  @impl true
  def create(name, limits) do
    with :ok <- valid(name),
         {_, 0} <- tart(["clone", image(), name], 600),
         {_, 0} <-
           tart(
             ["set", name, "--cpu", to_string(limits[:cpu] || 2)] ++
               ["--memory", to_string(limits[:memory_mib] || 2048)],
             60
           ),
         :ok <- start(name) do
      :ok
    else
      {:error, text} ->
        {:error, text}

      {output, status} ->
        # A half-made machine keeps its disk, so it goes away now.
        tart(["delete", name], 120)
        {:error, "Tart could not make the machine (#{status}): #{last(output)}"}
    end
  end

  @impl true
  def command(name, words, options \\ []) do
    case valid(name) do
      :ok ->
        # With `-i`, the guest reads the file of `:input`.
        flags = if options[:input], do: ["-i"], else: []
        tart(["exec"] ++ flags ++ [name | words], options[:timeout] || 600, options)

      {:error, text} ->
        {text, 126}
    end
  end

  @impl true
  def sleep(name) do
    with :ok <- valid(name) do
      case tart(["stop", name], 120) do
        {_, 0} -> :ok
        {output, status} -> if running?(name), do: failed("stop", status, output), else: :ok
      end
    end
  end

  @impl true
  def wake(name) do
    with :ok <- valid(name) do
      if running?(name), do: ready(name, @boot), else: start(name)
    end
  end

  @impl true
  def remove(name) do
    with :ok <- valid(name) do
      tart(["stop", name], 120)

      case tart(["delete", name], 300) do
        {_, 0} -> :ok
        {output, status} -> if known?(name), do: failed("delete", status, output), else: :ok
      end
    end
  end

  @impl true
  def list do
    case tart(["list", "--source", "local", "--format", "json"], 60) do
      {text, 0} ->
        case Jason.decode(text) do
          {:ok, rows} when is_list(rows) ->
            for %{"Name" => name} = row <- rows, Engine.name?(name) do
              %{
                name: name,
                running: row["Running"] == true,
                # Tart gives the used space in whole gigabytes.
                disk_bytes: if(is_integer(row["Size"]), do: row["Size"] * 1_000_000_000)
              }
            end

          _ ->
            []
        end

      _ ->
        []
    end
  end

  defp running?(name), do: Enum.any?(list(), &(&1.name == name and &1.running))
  defp known?(name), do: Enum.any?(list(), &(&1.name == name))

  defp start(name) do
    log = Path.join(logs(), name <> ".log")

    words =
      ["perl", "-MPOSIX", "-e", @detach, log, "tart", "run", "--no-graphics", "--no-audio"] ++
        ["--no-clipboard", name]

    case run(words, 30, []) do
      {_, 0} -> ready(name, @boot)
      {output, status} -> failed("run", status, output)
    end
  end

  # The guest agent answers when the guest can run a command.
  defp ready(name, seconds) do
    limit = System.monotonic_time(:second) + seconds
    wait(name, limit)
  end

  defp wait(name, limit) do
    case tart(["exec", name, "true"], 5) do
      {_, 0} ->
        :ok

      _ ->
        if System.monotonic_time(:second) < limit do
          Process.sleep(Application.get_env(:koba, :tart_wait, 500))
          wait(name, limit)
        else
          {:error,
           "The machine #{name} started, and it ran no command in #{@boot} seconds. Its image needs the Tart Guest Agent."}
        end
    end
  end

  defp logs do
    folder = Path.join([Work.home(), ".koba", "machines"])
    File.mkdir_p(folder)
    folder
  end

  defp valid(name) do
    if Engine.name?(name), do: :ok, else: {:error, "This is not the name of a machine of Koba."}
  end

  defp failed(word, status, output),
    do: {:error, "tart #{word} failed (#{status}): #{last(output)}"}

  defp last(output), do: output |> String.trim() |> String.slice(-300, 300)

  defp tart(words, timeout, options \\ []), do: run(["tart" | words], timeout, options)

  defp run(words, timeout, options) do
    runner = Application.get_env(:koba, :tart_runner, &Command.run/2)
    more = Keyword.take(options, [:input, :cd])
    runner.(words, [timeout: timeout, env: Work.environment()] ++ more)
  end
end
