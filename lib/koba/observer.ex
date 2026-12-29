defmodule Koba.Observer do
  @moduledoc "Reads a repository, saves a finding for each issue, and reports them."

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Koba.{Repo, Trackers, Workspace}
  alias Koba.Observer.{Failure, Read}
  alias Koba.Tickets
  alias Koba.Tickets.{Rules, Store}

  @topic "observer"

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)

  def broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :observed)

  @doc "An error changes nothing, so the last good state stays."
  def observe(repository, read \\ &Koba.GitHub.Client.read/1) do
    started_at = DateTime.utc_now()

    with {:ok, %{issues: issues, tags: tags}} <- read.(repository),
         tickets = Enum.map(issues, &Store.dump(&1, Rules.infer(&1, tags: tags))),
         :ok <- save(repository, tickets) do
      Repo.insert!(
        %Read{
          repository: repository,
          read_at: DateTime.utc_now(:second),
          started_at: started_at,
          tickets: tickets
        },
        on_conflict: {:replace, [:read_at, :started_at, :tickets]},
        conflict_target: :repository
      )

      Repo.delete_all(from f in Failure, where: f.repository == ^repository)
      broadcast()
    end
  end

  @doc """
  Reads these repositories from GitHub and Linear. Gives the name and the result of each one: `:ok`, or an
  error, which is then also in the log.
  """
  def read([]), do: []

  def read(repositories) do
    read = Application.get_env(:koba, :read_tracker) || tracker()

    # Four at a time, so that one slow answer does not hold all others.
    results =
      Task.async_stream(repositories, &observe(&1, read), max_concurrency: 4, timeout: :infinity)

    results =
      for {name, {:ok, result}} <- Enum.zip(repositories, results) do
        with {:error, reason} <- result do
          Logger.warning("read of #{name} failed: #{inspect(reason)}")
          failed(name, Koba.FailedReads.reason({:error, reason}))
        end

        {name, result}
      end

    told_people()
    results
  end

  # One notification for all new items of the owner. An error here must not fail the read.
  defp told_people do
    if Application.get_env(:koba, :people_notice, true), do: Koba.People.notify()
  rescue
    error -> Logger.warning("the notification for People failed: #{Exception.message(error)}")
  end

  defp failed(repository, reason) do
    Repo.insert!(
      %Failure{repository: repository, failed_at: DateTime.utc_now(:second), reason: reason},
      on_conflict: {:replace, [:failed_at, :reason]},
      conflict_target: :repository
    )

    broadcast()
  end

  @doc "The repositories whose last read failed, with the time. The last good tickets of each one stay."
  def failures, do: Repo.all(from f in Failure, order_by: f.repository)

  # One read of Linear serves all repositories.
  defp tracker do
    config = Workspace.config()
    linear = Trackers.linear(config, Workspace.local_work())
    &Trackers.read(&1, config, linear)
  end

  @doc "The name of a repository as Koba saved it, or nil. A name compares without case."
  def known(repository) do
    name = String.downcase(repository)
    Enum.find(names() ++ Workspace.sources(), &(String.downcase(&1) == name))
  end

  @doc "Each repository that Koba read, with its open tickets and the time of its last good read."
  def reads do
    ones = Enum.group_by(Tickets.Read.good(), & &1.repository)

    for read <- Repo.all(from r in Read, order_by: r.repository) do
      %{
        name: read.repository,
        read_at: read.read_at,
        tickets:
          read |> newest(ones[String.downcase(read.repository)] || []) |> Enum.map(&Store.load/1)
      }
    end
  end

  # The open tickets of a read of all, with each newer read of one ticket.
  defp newest(read, ones) do
    since = read && (read.started_at || read.read_at)
    all = (read && read.tickets) || []
    ones = for one <- ones, Tickets.Read.newer?(one, since), into: %{}, do: {one.number, one}
    known = MapSet.new(all, &to_string(&1["number"]))

    here =
      Enum.flat_map(all, fn ticket ->
        case ones[to_string(ticket["number"])] do
          nil -> [ticket]
          %{closed_at: nil, ticket: ticket} -> [ticket]
          _closed -> []
        end
      end)

    new =
      for {number, %{closed_at: nil, ticket: ticket}} <- ones, number not in known, do: ticket

    here ++ new
  end

  @doc """
  A ticket as Koba last read it, open or closed, as `{:ok, ticket}` or `{:error, reason}`. An earlier number of a
  ticket of Linear also finds it.
  """
  def ticket(repository, number) do
    open = Enum.find(report(repository).tickets, &(&1.number == number or number in &1.aliases))

    cond do
      open -> {:ok, open}
      one = good(repository, number) -> {:ok, Store.load(one.ticket)}
      true -> Store.fetch(repository, number)
    end
  end

  defp good(repository, number) do
    with %{ticket: %{}} = one <- Tickets.Read.get(repository, number), do: one, else: (_ -> nil)
  end

  def names, do: Repo.all(from r in Read, order_by: r.repository, select: r.repository)

  @doc "The number of open tickets of each repository, by tracker. The names are in lower case."
  def counts do
    for read <- reads(), into: %{} do
      {linear, github} = Enum.split_with(read.tickets, &is_binary(&1.number))
      {String.downcase(read.name), %{github: length(github), linear: length(linear)}}
    end
  end

  def report(repository) do
    read = Repo.get(Read, repository)
    tickets = read |> newest(Tickets.Read.good(repository)) |> Enum.map(&Store.load/1)
    %{last_good_read: read && read.read_at, tickets: tickets}
  end

  # Most tickets are the same as at the last read, and their agents have them.
  defp save(repository, tickets) do
    last = Repo.get(Read, repository)
    known = MapSet.new((last && last.tickets) || [])

    # One ticket that cannot be saved does not stop the others. The read then fails with the numbers and the
    # reasons of all of them, and the last good read of the repository stays.
    failed =
      for ticket <- tickets, ticket not in known, reduce: [] do
        failed ->
          case save_one(repository, ticket) do
            :ok -> failed
            {:error, reason} -> [{ticket["number"], reason} | failed]
          end
      end

    case Enum.reverse(failed) do
      [] -> :ok
      [{number, reason}] -> {:error, {:save, number, reason}}
      many -> {:error, {:saves, many}}
    end
  end

  defp save_one(repository, ticket) do
    Store.save(repository, ticket["number"], ticket)
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end
end
