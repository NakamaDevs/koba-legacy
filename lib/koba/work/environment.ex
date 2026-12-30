defmodule Koba.Work.Environment do
  @moduledoc """
  The services of one worktree of a ticket: its own database name, its own ports, and its own temporary folder.

  Two worktrees of one repository get different values, so their checks can run at the same time. The same
  worktree gets the same values in each step. Koba keeps them in `work_environments`. `wrap/2` gives them to the
  program of a step, and `free/1` removes them with the worktree.

  Koba gives the name of the database, and the tools of the repository make the database. `free/1` drops it on
  each server in `config :koba, :work_databases`. Without this setting, the server is the one that `PGHOST`,
  `PGPORT`, and `PGUSER` of Koba name, or `localhost:5432`.
  """
  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Koba.{Command, Repo, Work}
  alias Koba.Work.Run

  require Logger

  @primary_key {:slot, :integer, autogenerate: false}
  schema "work_environments" do
    field :worktree, :string
    field :run_id, :binary_id
    field :repository, :string
    field :number, :string
    field :server, :string
    field :name, :string
    field :database, :string
    field :port, :integer
    field :ports, :integer
    field :added_at, :utc_datetime_usec
    # A virtual machine. See `Koba.Sandbox.Machines`. All four are nil for a worktree.
    field :engine, :string
    field :state, :string
    field :used_at, :utc_datetime_usec
    field :memory_mib, :integer
  end

  # Below the ports that an operating system gives to a client by itself.
  @first 21_000
  @block 10
  @slots 1..900

  # The computer of the worktree makes the folder, because only it knows its home folder.
  @shell ~S"""
  folder=$HOME/.koba/tmp/$1
  shift
  if mkdir -p "$folder" 2> /dev/null; then
    chmod 700 "$folder" 2> /dev/null || :
    TMPDIR=$folder TMP=$folder TEMP=$folder KOBA_TMPDIR=$folder
    export TMPDIR TMP TEMP KOBA_TMPDIR
  fi
  exec "$@"
  """

  @doc """
  The environment of the worktree of a run. Makes it when it does not exist, with a number and ports that no
  other worktree has. Gives `{:ok, environment}` or `{:error, message}`.
  """
  def allocate(%{clone: "" <> _, folder: "" <> _} = run) do
    key = key(run)

    case Repo.get_by(__MODULE__, worktree: key) do
      nil -> add(run, key, 5)
      row -> {:ok, own(row, run)}
    end
  end

  def allocate(_), do: {:error, "This run has no worktree."}

  @doc "The environment of the worktree of a run, or nil. Makes nothing."
  def get(%{clone: "" <> _, folder: "" <> _} = run) do
    Repo.get_by(__MODULE__, worktree: key(run))
  rescue
    # Before the migration, a page must not fail.
    _ -> nil
  end

  def get(_), do: nil

  @doc "What a page shows: the database, the ports, and the temporary folder. Nil without an environment."
  def show(run) do
    if row = get(run) do
      %{
        database: row.database,
        ports: "#{row.port}-#{row.port + row.ports - 1}",
        folder: "~/.koba/tmp/#{row.name}"
      }
    end
  end

  @doc """
  The variables of a program in this environment, as pairs of a name and a value. The names with `KOBA_` are
  always the same. The other names are the ones that usual tools read. The temporary folder is not here, because
  `wrap/2` makes it on the computer of the worktree.
  """
  def variables(%__MODULE__{} = row) do
    port = to_string(row.port)

    [
      {"KOBA_ENVIRONMENT", row.name},
      {"KOBA_SLOT", to_string(row.slot)},
      {"KOBA_DATABASE", row.database},
      {"KOBA_PORT", port},
      {"KOBA_PORT_BASE", port},
      {"KOBA_PORT_COUNT", to_string(row.ports)},
      {"KOBA_PORT_LAST", to_string(row.port + row.ports - 1)},
      {"PORT", port},
      {"PGDATABASE", row.database},
      {"DATABASE_URL", url(row.database)},
      # The tests of Koba read this name. See `config/test.exs`.
      {"KOBA_TEST_DATABASE", row.database},
      # A project from `mix phx.new` puts this at the end of the name of its test database.
      {"MIX_TEST_PARTITION", to_string(row.slot)}
    ]
  end

  @doc """
  The words of a program, with the environment of the worktree of the run before them. The program gets the
  variables of `variables/1`, and `TMPDIR` with a folder that is made now. When Koba cannot make an environment,
  the words stay as they are, so the step still starts.
  """
  def wrap(run, command) do
    case allocate(run) do
      {:ok, row} ->
        if is_nil(row.server), do: File.mkdir_p(folder(row))

        ["env"] ++
          Enum.map(variables(row), fn {name, value} -> "#{name}=#{value}" end) ++
          ["sh", "-c", @shell, "koba-environment", row.name] ++ command

      {:error, _} ->
        command
    end
  rescue
    error ->
      Logger.warning("No environment for the worktree: #{Exception.message(error)}")
      command
  end

  @doc """
  Removes the environment of a worktree: its temporary folder, its database when it exists, and its line.
  Takes a run, the ID of a run, an environment, or the full path of a worktree on this computer. A second call
  does nothing. Always gives `:ok`.

  On another computer, Koba removes only the line. The folder `~/.koba/tmp/NAME` and the database stay there.
  """
  def free(%__MODULE__{} = row), do: release(row)

  def free(%Run{} = run) do
    key = if is_binary(run.clone) and is_binary(run.folder), do: key(run)
    each(from(e in __MODULE__, where: e.run_id == ^run.id or e.worktree == ^(key || "")))
  end

  def free("" <> text) do
    case Ecto.UUID.cast(text) do
      {:ok, id} -> each(from(e in __MODULE__, where: e.run_id == ^id))
      :error -> each(from(e in __MODULE__, where: e.worktree == ^("|" <> full(text))))
    end
  end

  def free(_), do: :ok

  defp each(query) do
    query |> Repo.all() |> Enum.each(&release/1)
    :ok
  rescue
    error ->
      Logger.warning("Koba could not free an environment: #{Exception.message(error)}")
      :ok
  end

  # A machine has no folder and no database on this computer. Its engine removes it with its disk.
  defp release(%{engine: "" <> _} = row) do
    Koba.Sandbox.Machines.remove(row.slot)
    :ok
  end

  defp release(row) do
    if is_nil(row.server) do
      File.rm_rf(folder(row))
      Enum.each(servers(), &drop(&1, row.database))
    end

    Repo.delete_all(from(e in __MODULE__, where: e.slot == ^row.slot))
    :ok
  rescue
    error ->
      Logger.warning("Koba could not free an environment: #{Exception.message(error)}")
      :ok
  end

  # The name has only small letters, digits, and `_`, so this is always a folder of Koba.
  defp folder(row), do: Path.join(root(), row.name)

  defp root, do: Path.join([Work.home(), ".koba", "tmp"])

  @doc """
  The temporary folders on this computer that have no line in `work_environments`, for example after a crash.
  Each one has its name, its bytes, and the time of its last change. Koba only offers to remove them.
  """
  def leftovers do
    names = MapSet.new(Repo.all(from(e in __MODULE__, where: is_nil(e.server), select: e.name)))

    for name <- list(root()), leftover?(name), name not in names do
      stat = File.lstat!(Path.join(root(), name), time: :posix)
      %{name: name, changed_at: DateTime.from_unix!(stat.mtime)}
    end
  rescue
    _ -> []
  end

  @doc """
  Removes one temporary folder that has no line, and the database of its name when it exists. Gives
  `{:ok, bytes}` with the measured size of the folder, or `{:error, message}`. A folder with a line stays.
  """
  def remove_leftover(name) do
    if Enum.any?(leftovers(), &(&1.name == name)) do
      folder = Path.join(root(), name)
      bytes = Koba.Sandbox.Worktree.disk(folder)
      File.rm_rf(folder)
      Enum.each(servers(), &drop(&1, "koba_" <> name))

      if File.exists?(folder),
        do: {:error, "Koba could not remove the folder."},
        else: {:ok, bytes}
    else
      {:error, "No temporary folder without an environment has this name."}
    end
  end

  defp list(folder) do
    case File.ls(folder) do
      {:ok, names} -> Enum.sort(names)
      _ -> []
    end
  end

  # Only a real folder with a name that Koba makes. A link is not followed.
  defp leftover?(name) do
    name =~ ~r/\A[a-z0-9_]{1,80}\z/ and
      match?({:ok, %{type: :directory}}, File.lstat(Path.join(root(), name)))
  end

  # A missing program, a server that does not answer, and a database that is not there are all no problem.
  defp drop(server, database) do
    words =
      ["dropdb", "--if-exists", "--force", "--no-password"] ++
        ["--host", server[:host], "--port", to_string(server[:port])] ++
        if(server[:user], do: ["--username", server[:user]], else: []) ++ [database]

    secret = if server[:password], do: [{"PGPASSWORD", server[:password]}], else: []

    case Command.run(words, timeout: 30, env: Work.environment() ++ secret) do
      {_, 0} -> :ok
      {output, status} -> Logger.info("dropdb #{database}: #{status} #{String.trim(output)}")
    end
  end

  defp servers do
    Application.get_env(:koba, :work_databases) ||
      [
        [
          host: System.get_env("PGHOST") || "localhost",
          port: System.get_env("PGPORT") || "5432",
          user: System.get_env("PGUSER"),
          password: System.get_env("PGPASSWORD")
        ]
      ]
  end

  defp url(database) do
    server = List.first(servers()) || [host: "localhost", port: "5432"]

    login =
      case {server[:user], server[:password]} do
        {nil, _} ->
          ""

        {user, nil} ->
          URI.encode_www_form(user) <> "@"

        {user, password} ->
          URI.encode_www_form(user) <> ":" <> URI.encode_www_form(password) <> "@"
      end

    "postgres://#{login}#{server[:host]}:#{server[:port]}/#{database}"
  end

  ## A new environment

  defp add(_run, _key, 0), do: {:error, "Koba found no free environment."}

  defp add(run, key, tries) do
    used = MapSet.new(Repo.all(from(e in __MODULE__, select: e.slot)))

    slot =
      Enum.find(@slots, fn slot ->
        slot not in used and (run.server != nil or open?(port(slot)))
      end)

    if slot do
      name = name(run, slot)

      Repo.insert!(
        %__MODULE__{
          slot: slot,
          worktree: key,
          run_id: run.id,
          repository: run.repository,
          number: run.number,
          server: run.server,
          name: name,
          database: "koba_" <> name,
          port: port(slot),
          ports: @block,
          added_at: DateTime.utc_now()
        },
        on_conflict: :nothing
      )

      # Another process can take the number, or make the environment of this worktree, at the same time.
      case Repo.get_by(__MODULE__, worktree: key) do
        nil -> add(run, key, tries - 1)
        row -> {:ok, row}
      end
    else
      {:error, "Koba found no free ports for the worktree."}
    end
  end

  # A new run in the same worktree keeps the database and the ports.
  defp own(%{run_id: id} = row, %{id: id}), do: row

  defp own(row, run) do
    Repo.update_all(from(e in __MODULE__, where: e.slot == ^row.slot), set: [run_id: run.id])
    %{row | run_id: run.id}
  end

  defp port(slot), do: @first + slot * @block

  # Koba can look only at its own computer. All ports of the block must be free.
  defp open?(first) do
    Enum.all?(first..(first + @block - 1), fn port ->
      case :gen_tcp.listen(port, []) do
        {:ok, socket} -> :gen_tcp.close(socket) == :ok
        _ -> false
      end
    end)
  end

  # PostgreSQL keeps 63 bytes of a name, and "koba_" comes before this one.
  defp name(run, slot) do
    repository = run.repository |> to_string() |> String.split("/") |> List.last() |> word(24)
    number = run.number |> to_string() |> word(16)

    [repository, number, to_string(slot)]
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

  # The computer, and the folder as its computer names it.
  defp key(%{server: nil} = run), do: "|" <> Path.expand(run.folder, full(run.clone))
  defp key(run), do: "#{run.server}|" <> Path.join(run.clone, run.folder)

  defp full("~/" <> path), do: Path.join(Work.home(), path)
  defp full(path), do: Path.expand(path)
end
