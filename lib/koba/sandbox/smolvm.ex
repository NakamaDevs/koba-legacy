defmodule Koba.Sandbox.Smolvm do
  @moduledoc """
  The engine smolvm: one small Linux virtual machine of libkrun for each environment. It runs on a Mac with
  Apple Silicon (Hypervisor.framework) and on Linux with KVM. Each machine has its own kernel, its own ports,
  and its own disk. The program needs no service and no administrator. This is the first engine of Koba.

  The image is `config :koba, :smolvm_image`, a usual container image from a registry. Without the setting,
  it is `ubuntu:24.04`. smolvm starts the image as a machine, and Koba runs each command with
  `smolvm machine exec`. Koba mounts no folder of the owner in the guest and gives it no variable, so a
  command there reads no key of the owner.

  What this engine does:

  - `sleep/1` is `smolvm machine pause`. It saves the memory and the disk, and then no process of the machine
    is on the host. `wake/1` is `smolvm machine resume`. The programs of the guest go on.
  - `config :koba, :machine_hosts` is the list of the hosts that the guest can reach. Without the setting,
    the guest reaches all hosts. With an empty list, the guest has no network.
  - The machine runs outside Koba, so it stays after a restart of Koba. `list/0` finds it again.

  A test gives its own function in `config :koba, :smolvm_runner`, so no test starts a machine.
  """
  @behaviour Koba.Sandbox.Engine

  alias Koba.{Command, Work}
  alias Koba.Sandbox.Engine

  @image "ubuntu:24.04"
  # Seconds until a new guest runs its first command. The first start also downloads the image.
  @boot 60

  @impl true
  def name, do: "smolvm"

  @impl true
  def installed? do
    case Application.get_env(:koba, :smolvm_installed) do
      nil -> program() != nil
      value -> value == true
    end
  end

  def image, do: Application.get_env(:koba, :smolvm_image, @image)

  @impl true
  def create(name, limits) do
    words =
      ["create", "--name", name, "--image", image()] ++
        ["--cpus", to_string(limits[:cpu] || 2), "--mem", to_string(limits[:memory_mib] || 2048)] ++
        network()

    with :ok <- valid(name),
         {_, 0} <- machine(words, 120),
         # The first start downloads the image.
         {_, 0} <- machine(["start", "--name", name], 600),
         :ok <- ready(name) do
      :ok
    else
      {:error, text} ->
        {:error, text}

      {output, status} ->
        # A half-made machine keeps its disk, so it goes away now.
        machine(["delete", "--name", name, "--force"], 120)
        {:error, "smolvm could not make the machine (#{status}): #{last(output)}"}
    end
  end

  @impl true
  def command(name, words, options \\ []) do
    case valid(name) do
      :ok ->
        # With `-i`, the guest reads the file of `:input`.
        flags = if options[:input], do: ["-i"], else: []

        machine(
          ["exec", "--name", name] ++ flags ++ ["--" | words],
          options[:timeout] || 600,
          options
        )

      {:error, text} ->
        {text, 126}
    end
  end

  @impl true
  def sleep(name) do
    with :ok <- valid(name) do
      case machine(["pause", "--name", name], 300) do
        {_, 0} -> :ok
        {output, status} -> if running?(name), do: failed("pause", status, output), else: :ok
      end
    end
  end

  @impl true
  def wake(name) do
    with :ok <- valid(name) do
      case state(name) do
        "running" -> ready(name)
        "paused" -> started(name, "resume")
        _ -> started(name, "start")
      end
    end
  end

  @impl true
  def remove(name) do
    with :ok <- valid(name) do
      case machine(["delete", "--name", name, "--force"], 300) do
        {_, 0} -> :ok
        {output, status} -> if state(name), do: failed("delete", status, output), else: :ok
      end
    end
  end

  @impl true
  def list do
    for %{"name" => name} = row <- rows(), Engine.name?(name) do
      %{name: name, running: row["state"] == "running", disk_bytes: disk(name)}
    end
  end

  defp rows do
    with {text, 0} <- machine(["ls", "--json"], 60),
         {:ok, rows} when is_list(rows) <- Jason.decode(text) do
      rows
    else
      _ -> []
    end
  end

  defp state(name), do: Enum.find_value(rows(), &(&1["name"] == name && &1["state"]))
  defp running?(name), do: state(name) == "running"

  # The space of the folder of the machine on the host: its disks, and its saved memory while it sleeps.
  defp disk(name) do
    with {folder, 0} <- machine(["data-dir", "--name", name], 30),
         {text, 0} <- run(["du", "-sk", String.trim(folder)], 60, []),
         {kilobytes, _} <- Integer.parse(String.trim(text)) do
      kilobytes * 1024
    else
      _ -> nil
    end
  end

  # `--net` opens the network. A list of hosts permits only these hosts.
  defp network do
    case Application.get_env(:koba, :machine_hosts) do
      nil -> ["--net"]
      hosts -> for host <- hosts, host?(host), word <- ["--allow-host", host], do: word
    end
  end

  defp host?(host),
    do: is_binary(host) and host =~ ~r/\A[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?\z/

  defp started(name, word) do
    case machine([word, "--name", name], 300) do
      {_, 0} -> ready(name)
      {output, status} -> failed(word, status, output)
    end
  end

  # The guest answers when it can run a command.
  defp ready(name), do: wait(name, System.monotonic_time(:second) + @boot)

  defp wait(name, limit) do
    case machine(["exec", "--name", name, "--", "true"], 10) do
      {_, 0} ->
        :ok

      _ ->
        if System.monotonic_time(:second) < limit do
          Process.sleep(Application.get_env(:koba, :smolvm_wait, 200))
          wait(name, limit)
        else
          {:error, "The machine #{name} started, and it ran no command in #{@boot} seconds."}
        end
    end
  end

  defp valid(name) do
    if Engine.name?(name), do: :ok, else: {:error, "This is not the name of a machine of Koba."}
  end

  defp failed(word, status, output),
    do: {:error, "smolvm machine #{word} failed (#{status}): #{last(output)}"}

  defp last(output), do: output |> String.trim() |> String.slice(-300, 300)

  # The program in the search path, or where the installer of smolvm puts it.
  defp program do
    usual = Path.join([Work.home(), ".smolvm", "smolvm"])
    System.find_executable("smolvm") || if(File.regular?(usual), do: usual)
  end

  defp machine(words, timeout, options \\ []) do
    program =
      if Application.get_env(:koba, :smolvm_runner), do: "smolvm", else: program() || "smolvm"

    run([program, "machine" | words], timeout, options)
  end

  defp run(words, timeout, options) do
    runner = Application.get_env(:koba, :smolvm_runner, &Command.run/2)
    more = Keyword.take(options, [:input, :cd])
    # This stops the record of use that smolvm keeps on the host.
    env = Work.environment() ++ [{"SMOLVM_USAGE", "0"}]
    runner.(words, [timeout: timeout, env: env] ++ more)
  end
end
