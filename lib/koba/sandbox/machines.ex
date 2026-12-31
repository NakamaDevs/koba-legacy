defmodule Koba.Sandbox.Machines do
  @moduledoc """
  The virtual machine of a ticket, and its record. See `docs/specs/k118-machine-for-each-ticket.md`.

  Each machine has one line in `work_environments`, with the name of its engine and its state: `ready`,
  `works`, or `sleeps`. The line is made before the machine, so a machine that Koba started always has one.
  A removed machine has no line. All machines have the same ports and the same name of the database in the
  guest, because each one has its own kernel.

  `leftovers/0` gives the machines of the engine that have no line, for example after a crash. Koba only
  offers to remove them.

  Koba makes no machine when the computer does not have the room for it. See `room/2`. A machine without
  work sleeps by itself. See `sleep_idle/0`.

  A server makes no machine: `Koba.Command` starts no program there.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Repo, ServerMode}
  alias Koba.Sandbox.{Engine, Hosts}
  alias Koba.Work.Environment

  @topic "machines"
  @slots 1..900
  @memory 2048
  @waits "Koba waits for free"
  @none "No virtual machine engine is installed on this computer. Koba can use smolvm " <>
          "(https://github.com/smol-machines/smolvm) and Tart (https://tart.run)."

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)

  @doc "Tells the pages that a machine or an image changed."
  def changed, do: broadcast()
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
        run_id: row.run_id,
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
  Makes a machine for a ticket and starts it. `options` can have `:memory_mib`, `:cpu`, `:image` with a
  prepared image of `Koba.Sandbox.Images`, `:hosts` with the list of the hosts of this machine, and `:run_id`
  for the machine of the steps of a run. Gives `{:ok, line}` or `{:error, message}`. The same ticket can
  have more than one machine.
  """
  def create(repository, number, options \\ []) do
    repository = String.trim(to_string(repository))
    number = String.trim(to_string(number))
    memory = options[:memory_mib] || @memory
    image = options[:image]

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
        with :ok <- room(memory, image && image[:machine_bytes]),
             {:ok, row} <- add(repository, number, memory, options[:run_id], 5) do
          limits = %{
            memory_mib: memory,
            cpu: options[:cpu],
            image: image && image[:file],
            # A machine from a prepared image never has the open network. See `Koba.Sandbox.Hosts`.
            hosts: options[:hosts] || (image && Hosts.of(repository))
          }

          case Engine.current().create(machine(row), limits) do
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

  # The disk of a new machine from a default image, when no image says its own number.
  @disk 256 * 1_048_576

  @doc """
  If the computer has the room for one more machine: its memory and its disk, each one with the reserve of
  the settings. Gives `:ok`, or `{:error, message}` with what is missing. A computer that gives no number
  counts as free.
  """
  def room(memory_mib, disk_bytes \\ nil) do
    setting = Koba.Work.setting()
    free = free()
    memory = memory_mib + (setting.machine_memory_reserve || 0)
    disk = div(disk_bytes || @disk, 1_048_576) + (setting.machine_disk_reserve || 0)

    cond do
      is_integer(free[:memory_free]) and free.memory_free < memory ->
        {:error,
         "#{@waits} memory: the computer has #{free.memory_free} MiB, and a new machine needs " <>
           "#{memory} MiB with the reserve."}

      is_integer(free[:disk_free]) and free.disk_free < disk ->
        {:error,
         "#{@waits} disk: the computer has #{free.disk_free} MiB, and a new machine needs " <>
           "#{disk} MiB with the reserve."}

      true ->
        :ok
    end
  end

  @doc "If a message of `create/3` says that the computer has no room now. Then a later try can pass."
  def no_room?(text), do: is_binary(text) and String.starts_with?(text, @waits)

  # The free memory and the free disk of this computer in MiB. A test gives its own numbers.
  defp free do
    case Application.get_env(:koba, :machine_free) do
      nil -> Koba.Work.Sampler.measure()
      %{} = numbers -> numbers
      function when is_function(function, 0) -> function.()
    end
  rescue
    _ -> %{}
  end

  @doc "The settings of the machines, as the page and the actions show them."
  def settings do
    setting = Koba.Work.setting()

    %{
      checks: setting.checks_place,
      memory_reserve: setting.machine_memory_reserve,
      disk_reserve: setting.machine_disk_reserve,
      idle: setting.machine_idle
    }
  end

  @doc "The open runs that wait for memory or for disk, with the message of each one."
  def waiting do
    Repo.all(
      from(r in Koba.Work.Run,
        where: is_nil(r.finished_at) and like(r.message, ^(@waits <> "%")),
        order_by: r.changed_at,
        select: %{repository: r.repository, number: r.number, message: r.message}
      )
    )
  rescue
    _ -> []
  end

  @doc "The machine of the steps of a ticket, or nil. A machine of a trial or of the button is not one."
  def of_ticket(repository, number) do
    Repo.one(
      from(e in Environment,
        where: e.repository == ^repository and e.number == ^to_string(number),
        where: not is_nil(e.engine) and not is_nil(e.run_id),
        order_by: e.slot,
        limit: 1
      )
    )
  end

  @doc "Gives the machine of a ticket to a newer run of the same ticket."
  def own(%{run_id: id} = row, %{id: id}), do: row

  def own(row, run) do
    Repo.update_all(from(e in Environment, where: e.slot == ^row.slot), set: [run_id: run.id])
    %{row | run_id: run.id}
  end

  @doc "Removes the machines of the steps of a run. Gives the number of the machines that went away."
  def remove_of_run(run_id) do
    slots =
      Repo.all(
        from(e in Environment,
          where: e.run_id == ^run_id and not is_nil(e.engine),
          select: e.slot
        )
      )

    Enum.count(slots, &(remove(&1) == :ok))
  rescue
    _ -> 0
  end

  @doc """
  Lets each machine sleep that had no work for the idle time of the settings. A machine that works now stays
  awake. These are two small reads of the database when no machine is idle. Gives the number of the machines.
  """
  def sleep_idle do
    minutes = Koba.Work.setting().machine_idle || 0

    if ServerMode.on?() or minutes <= 0 do
      0
    else
      limit = DateTime.add(DateTime.utc_now(), -minutes * 60, :second)

      rows =
        Repo.all(
          from(e in Environment,
            where: not is_nil(e.engine) and e.state == "ready" and e.used_at < ^limit,
            select: e.slot
          )
        )

      Enum.count(rows, &match?({:ok, _}, sleep(&1)))
    end
  rescue
    _ -> 0
  end

  @doc """
  Puts a revision of a clone into `$HOME/work` of the machine, with the history of Git. The folder keeps the
  files that Git does not know, for example the build files of an earlier step. Koba writes nothing in the
  clone. Gives `:ok` or `{:error, message}`.

  The guest has no server of Git. So Koba gives it the place where the revision left the default branch of
  the server, under the name of that branch, for example `origin/main`. A check that compares with this
  branch, for example the tests of the changed code, then works in the guest as in the worktree.
  """
  def put(slot, clone, revision) do
    file = Path.join(System.tmp_dir!(), "koba-machine-#{System.unique_integer([:positive])}.pack")
    script = ~s(git -C "$1" rev-list --objects "$2" | git -C "$1" pack-objects --stdout -q > "$3")

    guest = ~S"""
    set -e
    mkdir -p "$HOME/work"
    cd "$HOME/work"
    [ -d .git ] || git init -q
    git index-pack --stdin > /dev/null
    git -c advice.detachedHead=false checkout -q -f --detach "$1"
    if [ -n "${2:-}" ]; then
      git update-ref "refs/remotes/$2" "$3"
      git symbolic-ref refs/remotes/origin/HEAD "refs/remotes/$2"
    fi
    """

    try do
      with true <- revision =~ ~r/\A[0-9a-f]{40,64}\z/ || {:error, "This is not a revision."},
           {_, 0} <-
             Koba.Command.run(["sh", "-c", script, "koba", clone, revision, file], timeout: 300),
           {:ok, _, 0} <-
             command(slot, as_user(["sh", "-c", guest, "koba", revision | base(clone, revision)]),
               input: file,
               timeout: 300
             ) do
        :ok
      else
        {:ok, output, status} -> {:error, "status #{status}: #{String.slice(output, -500, 500)}"}
        {:error, text} -> {:error, text}
        {output, status} -> {:error, "git, status #{status}: #{String.slice(output, -500, 500)}"}
      end
    after
      File.rm(file)
    end
  end

  # The default branch of the server, and the commit where the revision left it. The commit is in the pack,
  # because it is before the revision. A clone without such a branch gives nothing.
  defp base(clone, revision) do
    git = ["git", "--no-optional-locks", "-C", clone]

    with {head, 0} <-
           Koba.Command.run(git ++ ~w(symbolic-ref --quiet --short refs/remotes/origin/HEAD),
             timeout: 30
           ),
         branch = String.trim(head),
         true <- branch =~ ~r/\Aorigin\/[A-Za-z0-9][A-Za-z0-9._\/-]{0,100}\z/,
         false <- branch =~ ~r/\.\.|\/\/|\.lock|\/\z/,
         {commit, 0} <- Koba.Command.run(git ++ ["merge-base", revision, branch], timeout: 30),
         commit = String.trim(commit),
         true <- commit =~ ~r/\A[0-9a-f]{40,64}\z/ do
      [branch, commit]
    else
      _ -> []
    end
  end

  @doc """
  The words of a command for the user of the checks. A prepared image has the program `koba-user` for
  this, so a check does not run as `root`. In another image, the command runs as before.
  """
  def as_user(words) do
    script =
      ~s(if command -v koba-user > /dev/null 2>&1; then exec koba-user "$@"; else exec "$@"; fi)

    ["sh", "-c", script, "koba" | words]
  end

  @doc "Starts the services of a prepared image, for example PostgreSQL. Another image has none."
  def services(slot) do
    script = "if command -v koba-services > /dev/null; then koba-services; fi"

    case command(slot, ["sh", "-lc", script], timeout: 120) do
      {:ok, _, 0} -> :ok
      {:ok, output, status} -> {:error, "The services did not start (#{status}): #{output}"}
      {:error, text} -> {:error, text}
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

  defp add(_repository, _number, _memory, _run, 0),
    do: {:error, "Koba found no free environment."}

  defp add(repository, number, memory, run, tries) do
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
              run_id: run,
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
        else: add(repository, number, memory, run, tries - 1)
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
