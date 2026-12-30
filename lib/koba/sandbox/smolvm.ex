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
  - `config :koba, :machine_hosts` is the list of the hosts that the guest can reach. With an empty list,
    the guest has no network. Without the setting, a machine from the base image reaches all hosts. A
    machine from a prepared image always gets a list from `Koba.Sandbox.Hosts`.
  - `create/2` with `:image` makes the machine from a prepared image of `Koba.Sandbox.Images`, and
    `:hosts` gives its own list of hosts. `build/5` makes such an image.
  - The machine runs outside Koba, so it stays after a restart of Koba. `list/0` finds it again.

  A test gives its own function in `config :koba, :smolvm_runner`, so no test starts a machine.
  """
  @behaviour Koba.Sandbox.Engine

  alias Koba.{Command, Work}
  alias Koba.Sandbox.{Engine, Hosts}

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
    # A prepared image of `Koba.Sandbox.Images` is a file. Each other image is a name of a registry.
    source =
      case limits[:image] do
        "/" <> _ = file -> ["--from", file]
        _ -> ["--image", image()]
      end

    words =
      ["create", "--name", name] ++
        source ++
        ["--cpus", to_string(limits[:cpu] || 2), "--mem", to_string(limits[:memory_mib] || 2048)] ++
        network(limits[:hosts])

    with :ok <- valid(name),
         {_, 0} <- machine(words, 300),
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

  @doc """
  Builds a prepared image. It makes a machine from `image` with the open network, puts the files of the
  archive `files` in `$HOME/image`, runs `script`, and packs the stopped machine into `output.smolmachine`.
  The machine of the build goes away at the end, also after a failure. Gives `{:ok, %{disk_bytes: bytes}}`
  with the folder of the machine on the host, or `{:error, message}`.
  """
  def build(name, image, files, script, output) do
    with :ok <- valid(name) do
      # A machine of a build that stopped before its end.
      if state(name), do: machine(["delete", "--name", name, "--force"], 120)

      create = ["create", "--name", name, "--image", image, "--cpus", "4", "--mem", "4096"]
      unpack = ["sh", "-c", ~s(mkdir -p "$HOME/image" && tar -x -C "$HOME/image")]

      result =
        with {:create, {_, 0}} <- {:create, machine(create ++ ["--net"], 120)},
             {:start, {_, 0}} <- {:start, machine(["start", "--name", name], 600)},
             :ok <- ready(name),
             {:files, {_, 0}} <- {:files, command(name, unpack, input: files, timeout: 120)},
             {:setup, {_, 0}} <- {:setup, command(name, ["sh", "-c", script], timeout: 3600)},
             bytes = disk(name),
             {:stop, {_, 0}} <- {:stop, machine(["stop", "--name", name], 300)},
             {:pack, {_, 0}} <-
               {:pack, smolvm(["pack", "create", "--from-vm", name, "-o", output], 1800)} do
          {:ok, %{disk_bytes: bytes}}
        else
          {:error, text} ->
            {:error, text}

          {step, {text, status}} ->
            {:error, "The build stopped at #{step} (#{status}): #{last(text)}"}
        end

      machine(["delete", "--name", name, "--force"], 120)
      # smolvm also writes a program that starts the image by itself. Koba needs only the image.
      File.rm(output)
      result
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

  # `--net` opens the network. A list of hosts permits only these hosts. `:all` is for a build.
  defp network(:all), do: ["--net"]
  defp network(nil), do: network(Application.get_env(:koba, :machine_hosts) || :all)

  defp network(hosts) when is_list(hosts),
    do: for(host <- hosts, Hosts.host?(host), word <- ["--allow-host", host], do: word)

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

  defp machine(words, timeout, options \\ []), do: smolvm(["machine" | words], timeout, options)

  defp smolvm(words, timeout, options \\ []) do
    program =
      if Application.get_env(:koba, :smolvm_runner), do: "smolvm", else: program() || "smolvm"

    run([program | words], timeout, options)
  end

  defp run(words, timeout, options) do
    runner = Application.get_env(:koba, :smolvm_runner, &Command.run/2)
    more = Keyword.take(options, [:input, :cd])
    # This stops the record of use that smolvm keeps on the host.
    env = Work.environment() ++ [{"SMOLVM_USAGE", "0"}]
    runner.(words, [timeout: timeout, env: env] ++ more)
  end
end
