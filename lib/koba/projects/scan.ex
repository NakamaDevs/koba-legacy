defmodule Koba.Projects.Scan do
  @moduledoc """
  What the files of each repository say, as its default branch has them: the items of the setup list, the
  dependencies, the lock files with their packages, and the telemetry. One read of each clone gives all of
  them. See issues 93, 46, 89, and 51.

  A repository without a clone on this computer has no row, and its pages say "not known".
  """
  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Koba.{Dependencies, Projects, Repo, TelemetryMap, Workspace}
  alias Koba.Projects.Files
  alias Koba.Security.Locks

  @topic "projects"
  # The most packages of one repository that Koba keeps.
  @most 20_000

  @primary_key {:repository, :string, autogenerate: false}
  schema "repository_scans" do
    field :commit, :string
    field :committed_at, :string
    field :error, :string
    field :setup, :map, default: %{}
    field :dependencies, {:array, :map}, default: []
    field :locks, {:array, :map}, default: []
    field :packages, {:array, :map}, default: []
    field :telemetry, {:array, :map}, default: []
    field :read_at, :utc_datetime
  end

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  def broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :projects_scanned)

  def all, do: Repo.all(from s in __MODULE__, order_by: fragment("lower(?)", s.repository))

  @doc "The rows by the name of the repository in small letters."
  def by_name, do: Map.new(all(), &{String.downcase(&1.repository), &1})

  @doc "The time of the oldest read, or nil when no repository has one."
  def read_at do
    Repo.one(from s in __MODULE__, select: min(s.read_at))
  end

  @doc "Reads all clones, and forgets the repositories that are gone."
  def observe(clones \\ Workspace.clones()) do
    config = Workspace.config()
    names = Map.keys(clones)

    rows =
      clones
      |> Task.async_stream(fn {repository, folder} -> read(repository, folder, config, names) end,
        max_concurrency: 4,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, row} -> row end)
      |> Dependencies.Scanner.across(clones)

    for row <- rows,
        do: Repo.insert!(row, on_conflict: :replace_all, conflict_target: :repository)

    Repo.delete_all(from s in __MODULE__, where: s.repository not in ^names)
    broadcast()
    {:ok, "#{length(rows)} repositories read, #{Enum.count(rows, & &1.error)} with an error"}
  end

  defp read(repository, folder, config, names) do
    row = %__MODULE__{repository: repository, read_at: DateTime.utc_now(:second)}

    with {:ok, head} <- Files.head(repository, folder),
         {:ok, paths} <- Files.list(folder, head.ref) do
      {locks, packages} = locks(folder, head.ref, paths)

      %{
        row
        | commit: head.commit,
          committed_at: head.date,
          setup: Projects.found(config, paths),
          dependencies:
            Dependencies.Scanner.find(repository, folder, head.ref, paths, names, locks),
          locks: locks,
          packages: packages,
          telemetry: TelemetryMap.read(folder, head.ref, paths)
      }
    else
      {:error, message} -> %{row | error: message}
    end
  rescue
    # One repository with a file that Koba cannot read must not stop the others.
    error ->
      %__MODULE__{
        repository: repository,
        read_at: DateTime.utc_now(:second),
        error: Exception.message(error) |> String.slice(0, 300)
      }
  end

  defp locks(folder, ref, paths) do
    read =
      for path <- paths, Locks.lock?(path) do
        ecosystem = Locks.ecosystem(path)

        case Locks.parse(path, Files.read(folder, ref, path) || "") do
          {:ok, packages} ->
            packages = Enum.uniq(packages)

            {%{
               "file" => path,
               "ecosystem" => ecosystem,
               "count" => length(packages),
               "error" => nil
             }, Enum.map(packages, &Map.merge(&1, %{"file" => path, "ecosystem" => ecosystem}))}

          {:error, reason} ->
            {%{"file" => path, "ecosystem" => ecosystem, "count" => 0, "error" => reason}, []}
        end
      end

    {Enum.map(read, &elem(&1, 0)), read |> Enum.flat_map(&elem(&1, 1)) |> Enum.take(@most)}
  end
end
