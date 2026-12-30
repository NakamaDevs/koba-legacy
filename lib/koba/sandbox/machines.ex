defmodule Koba.Sandbox.Machines do
  @moduledoc """
  The virtual machine of a ticket, and its record. See `docs/specs/k118-machine-for-each-ticket.md`.

  Each machine has one line in `work_environments`, with the name of its engine and its state: `ready`,
  `works`, or `sleeps`. The line is made before the machine, so a machine that Koba started always has one.
  A removed machine has no line. All machines have the same ports and the same name of the database in the
  guest, because each one has its own kernel.

  `leftovers/0` gives the machines of the engine that have no line, for example after a crash. Koba only
  offers to remove them.

  A server makes no machine: `Koba.Command` starts no program there.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Repo, ServerMode}
  alias Koba.Sandbox.Engine
  alias Koba.Work.Environment

  @topic "machines"
  @slots 1..900
  @memory 2048
  @none "No virtual machine engine is installed on this computer. Koba can use smolvm " <>
          "(https://github.com/smol-machines/smolvm) and Tart (https://tart.run)."

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  defp broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :machines_changed)

  @doc "The text for a computer without an engine."
  def none, do: @none

  @doc "The name of the engine of this computer, or nil when its program is not installed."
  def engine, do: if(!ServerMode.on?(), do: Engine.installed())

  @doc "The names of all engines that are installed on this computer, in the order of preference."
  def engines, do: if(ServerMode.on?(), do: [], else: Enum.map(Engine.present(), & &1.name()))

  @doc """
  All environments, the newest first: the worktrees with their own services, and the machines. A machine
  also has `running`, what its engine says now, and the bytes of its disk. They are nil when the engine
  gives no answer.
  """
  def list do
    rows = Repo.all(from(e in Environment, order_by: [desc: e.added_at]))

    machines =
      if Enum.any?(rows, & &1.engine),
        do: Map.new(found(), &{{&1.engine, &1.name}, &1}),
        else: %{}

    for row <- rows do
      machine = machines[{row.engine, machine(row)}]

      %{
        slot: row.slot,
        repository: row.repository,
        number: row.number,
        name: row.name,
        server: row.server,
        engine: row.engine,
        state: row.state,
        memory_mib: row.memory_mib,
        added_at: row.added_at,
        used_at: row.used_at,
        running: machine && machine.running,
        disk_bytes: machine && machine.disk_bytes
      }
    end
  rescue
    # Before the migration, a page must not fail.
    _ -> []
  end

  @doc "The machines of the engines without a line. Each one has its name, its engine and the bytes of its disk."
  def leftovers do
    names =
      MapSet.new(
        Repo.all(from(e in Environment, where: not is_nil(e.engine))),
        &{&1.engine, machine(&1)}
      )

    Enum.reject(found(), &({&1.engine, &1.name} in names))
  rescue
    _ -> []
  end

  # The machines of all installed engines, each one with the name of its engine.
  defp found do
    if ServerMode.on?() do
      []
    else
      for engine <- Enum.uniq(List.wrap(engine() && Engine.current()) ++ Engine.present()),
          machine <- engine.list(),
          do: Map.put(machine, :engine, engine.name())
    end
  end

  @doc """
  Makes a machine for a ticket and starts it. `options` can have `:memory_mib` and `:cpu`. Gives
  `{:ok, line}` or `{:error, message}`. The same ticket can have more than one machine.
  """
  def create(repository, number, options \\ []) do
    repository = String.trim(to_string(repository))
    number = String.trim(to_string(number))

    cond do
      ServerMode.on?() ->
        {:error, ServerMode.text()}

      not (repository =~ ~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,99}\/[A-Za-z0-9._-]{1,100}\z/) ->
        {:error, "Write the repository as owner/name."}

      not (number =~ ~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,39}\z/) ->
        {:error, "Write the number of the ticket, such as 7 or APP-7."}

      engine() == nil ->
        {:error, @none}

      true ->
        memory = options[:memory_mib] || @memory

        with {:ok, row} <- add(repository, number, memory, 5) do
          case Engine.current().create(machine(row), %{memory_mib: memory, cpu: options[:cpu]}) do
            :ok ->
              broadcast()
              {:ok, row}

            {:error, text} ->
              Repo.delete_all(from(e in Environment, where: e.slot == ^row.slot))
              broadcast()
              {:error, text}
          end
        end
    end
  end

  @doc "Runs a command in the machine of a line. Gives `{:ok, output, status}` or `{:error, message}`."
  def command(slot, words, options \\ []) when is_list(words) do
    with {:ok, row} <- get(slot),
         :ok <- awake(row) do
      mark(row, "works")
      {output, status} = Engine.named(row.engine).command(machine(row), words, options)
      mark(row, "ready")
      {:ok, output, status}
    end
  end

  # A step wakes a machine that sleeps.
  defp awake(%{state: "sleeps"} = row), do: with({:ok, _} <- wake(row.slot), do: :ok)
  defp awake(_row), do: :ok

  @doc "Lets the machine sleep. Its disk stays."
  def sleep(slot), do: change(slot, :sleep, "sleeps")

  @doc "Wakes a machine that sleeps."
  def wake(slot), do: change(slot, :wake, "ready")

  defp change(slot, message, state) do
    with {:ok, row} <- get(slot) do
      case apply(Engine.named(row.engine), message, [machine(row)]) do
        :ok -> {:ok, mark(row, state)}
        {:error, text} -> {:error, text}
      end
    end
  end

  @doc """
  Removes the machine with its disk, and then its line. The line stays when the engine could not remove the
  machine, so Koba does not lose a machine.
  """
  def remove(slot) do
    with {:ok, row} <- get(slot) do
      case Engine.named(row.engine).remove(machine(row)) do
        :ok ->
          Repo.delete_all(from(e in Environment, where: e.slot == ^row.slot))
          broadcast()
          :ok

        {:error, text} ->
          {:error, text}
      end
    end
  end

  @doc "Removes a machine of the engine that has no line."
  def remove_leftover(name) do
    cond do
      ServerMode.on?() ->
        {:error, ServerMode.text()}

      true ->
        case Enum.find(leftovers(), &(&1.name == name)) do
          nil -> {:error, "No machine without an environment has this name."}
          machine -> Engine.named(machine.engine).remove(name)
        end
    end
  end

  @doc "The name of the machine of a line in its engine."
  def machine(%{name: name}), do: "koba-" <> String.replace(name, "_", "-")

  defp get(slot) do
    row = is_integer(slot) && Repo.get(Environment, slot)

    cond do
      ServerMode.on?() -> {:error, ServerMode.text()}
      row == nil or row == false -> {:error, "Koba has no environment with this number."}
      row.engine == nil -> {:error, "This environment is a worktree, and not a machine."}
      Engine.named(row.engine) == nil -> {:error, "Its engine is not installed on this computer."}
      true -> {:ok, row}
    end
  end

  defp mark(row, state) do
    now = DateTime.utc_now()

    Repo.update_all(from(e in Environment, where: e.slot == ^row.slot),
      set: [state: state, used_at: now]
    )

    broadcast()
    %{row | state: state, used_at: now}
  end

  defp add(_repository, _number, _memory, 0), do: {:error, "Koba found no free environment."}

  defp add(repository, number, memory, tries) do
    used = MapSet.new(Repo.all(from(e in Environment, select: e.slot)))
    slot = Enum.find(@slots, &(&1 not in used))
    now = DateTime.utc_now()

    if slot do
      name = name(repository, number, slot)
      engine = Engine.current().name()

      {count, _} =
        Repo.insert_all(
          Environment,
          [
            %{
              slot: slot,
              worktree: "#{engine}|koba-#{String.replace(name, "_", "-")}",
              repository: repository,
              number: number,
              name: name,
              # The same in each guest.
              database: "koba",
              port: 4000,
              ports: 10,
              added_at: now,
              engine: engine,
              state: "ready",
              used_at: now,
              memory_mib: memory
            }
          ],
          on_conflict: :nothing
        )

      # Another process can take the number at the same time.
      if count == 1,
        do: {:ok, Repo.get(Environment, slot)},
        else: add(repository, number, memory, tries - 1)
    else
      {:error, "Koba found no free environment."}
    end
  end

  defp name(repository, number, slot) do
    [repository |> String.split("/") |> List.last() |> word(24), word(number, 16), "#{slot}"]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("_")
  end

  defp word(text, length) do
    text
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "_")
    |> String.trim("_")
    |> String.slice(0, length)
    |> String.trim("_")
  end
end
