defmodule Koba.Cleanup do
  @moduledoc """
  What closed tickets left on this computer, and which of it is safe to clean.

  This module reads, and it removes nothing. `Koba.Cleanup.Remover` removes what the owner confirmed (#5).
  See `docs/specs/k5-leftovers.md`.
  """

  alias Koba.Cleanup.{Disk, Read}
  alias Koba.{Board, Flow, Pulls, Repo, Tickets, Trackers, Workspace}

  @topic "cleanup"
  @id 1

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)

  def observe(disk \\ &disk/0, closed \\ &closed/0) do
    %{items: items, shared: shared} = disk.()
    save(disk: %{"items" => items, "shared" => shared}, read_at: DateTime.utc_now(:second))

    started_at = DateTime.utc_now()

    result =
      with {:ok, tickets} <- closed.() do
        save(closed: %{"tickets" => tickets}, started_at: started_at)
        Koba.Work.Server.closed_tickets()
        :ok
      end

    Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :cleanup_observed)
    result
  end

  @doc "`only` is a list of repository names. An empty list means all."
  def report(only \\ []) do
    read = Repo.get(Read, @id) || %Read{}
    shown = &Board.selected?(&1["repository"], only)
    by_ticket = read.disk["items"] |> Enum.filter(shown) |> Enum.group_by(&key/1)
    closed = read |> closed_tickets() |> Enum.filter(shown)

    tickets =
      for ticket <- closed, items = by_ticket[key(ticket)] do
        Map.merge(group(items), %{
          repository: ticket["repository"],
          number: ticket["number"],
          title: ticket["title"],
          url: ticket["url"],
          closed_on: String.slice(ticket["closed_at"], 0, 10)
        })
      end

    other =
      for {{repository, nil}, items} <- by_ticket,
          do: Map.put(group(items), :repository, repository)

    all = Enum.flat_map(tickets, & &1.items)

    %{
      tickets: Enum.sort_by(tickets, &{-&1.kb, Board.order(&1.number)}),
      other: Enum.sort_by(other, &(-&1.kb)),
      closed: length(closed),
      kb: sum(all, "kb"),
      safe_kb: all |> Enum.filter(&match?({:safe, _}, verdict([&1]))) |> sum("kb"),
      shared: read.disk["shared"],
      read_at: read.read_at
    }
  end

  @doc """
  The closed tickets that still have an open pull request, one time each. `shown` are the open
  tickets, because an issue can open again after the read of the closed ones.
  """
  def open_pulls(only, shown) do
    read = Repo.get(Read, @id) || %Read{}
    index = Pulls.open_index()
    again = MapSet.new(shown, & &1.url)

    for ticket <- read |> closed_tickets() |> Enum.uniq_by(& &1["url"]),
        Board.selected?(ticket["repository"], only),
        ticket["url"] not in again,
        pulls = pulls(ticket, index),
        pulls != [] do
      %{
        repository: ticket["repository"],
        number: ticket["number"],
        title: ticket["title"],
        url: ticket["url"],
        pulls: pulls
      }
    end
  end

  defp pulls(ticket, index) do
    Pulls.of(%{number: ticket["number"], aliases: [], links: []}, ticket["repository"], index)
  end

  # The list of the closed tickets with each newer read of one ticket. A read of all closed ones can leave out a
  # ticket of Linear, so an older read that saw it closed also counts.
  defp closed_tickets(read) do
    all = read.closed["tickets"] || []
    ones = Tickets.Read.good()
    key = &{String.downcase(&1["repository"]), to_string(&1["number"])}

    newer =
      for one <- ones, Tickets.Read.newer?(one, since(read)), into: MapSet.new(), do: id(one)

    known = MapSet.new(all, key)

    names =
      if ones == [], do: %{}, else: Map.new(Koba.Observer.names(), &{String.downcase(&1), &1})

    Enum.reject(all, &(key.(&1) in newer)) ++
      for %{closed_at: %DateTime{}} = one <- ones,
          id(one) in newer or (one.number =~ "-" and id(one) not in known) do
        one.ticket
        |> Map.take(~w(number title url))
        |> Map.merge(%{
          "repository" => names[one.repository] || one.repository,
          "closed_at" => DateTime.to_iso8601(one.closed_at)
        })
      end
  end

  defp id(one), do: {one.repository, one.number}
  defp since(read), do: read.started_at || read.read_at

  @doc "When a ticket was closed, or nil when the last read of the closed ones does not have it."
  def closed_at(repository, number) do
    read = Repo.get(Read, @id) || %Read{}
    name = String.downcase(repository)

    ticket =
      Enum.find(
        closed_tickets(read),
        &(&1["number"] == number and String.downcase(&1["repository"]) == name)
      )

    with %{"closed_at" => text} <- ticket,
         {:ok, time, _offset} <- DateTime.from_iso8601(text),
         do: time,
         else: (_ -> nil)
  end

  defp key(item), do: {item["repository"], item["number"]}

  @doc """
  The saved items of one ticket of a repository. `number` is nil for the work with no ticket number in its
  name. A closed ticket and an open one have the same answer: the caller decides what is safe.
  """
  def items(repository, number) do
    read = Repo.get(Read, @id) || %Read{}
    name = String.downcase(repository)

    for item <- read.disk["items"] || [],
        String.downcase(item["repository"]) == name,
        to_string(item["number"] || "") == to_string(number || ""),
        do: item
  end

  @doc """
  Reads these items again now, directly before a removal. The answer has each item that is still there,
  with the same fields as a saved one. An item that is gone is not in it.
  """
  def fresh(repository, items) do
    directory = Workspace.clone(repository)
    config = Workspace.config()
    default = Workspace.default_branch(repository, directory, config)
    stages = Flow.stages(config, repository, default)
    pulls = safe(Pulls.merged()[String.downcase(repository)])
    wanted = MapSet.new(items, &{&1["branch"], &1["folder"]})
    branches = for {branch, _folder} <- wanted, branch != nil, into: MapSet.new(), do: branch
    folders = for {nil, "" <> folder} <- wanted, do: folder

    only = fn found ->
      found.branch in branches or
        (found.branch == nil and found.folder != nil and
           Enum.any?(folders, &String.ends_with?(found.folder, &1)))
    end

    directory
    |> Disk.items(Disk.used_folders(), config["linear"]["teams"], stages, pulls, only)
    |> Enum.filter(&({&1["branch"], &1["folder"]} in wanted))
    |> Enum.map(&Map.put(&1, "repository", repository))
  end

  @doc "Reads the disk again after a removal, and tells the pages. It does not read the closed tickets."
  def read_disk do
    %{items: items, shared: shared} = disk()
    save(disk: %{"items" => items, "shared" => shared}, read_at: DateTime.utc_now(:second))
    Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :cleanup_observed)
    :ok
  end

  @doc "Whether all items are safe to clean. Only a clear answer to each question is safe."
  def verdict(items) do
    in_use = if Enum.any?(items, &(&1["in_use"] == true)), do: ["a program runs in it"], else: []

    bases = items |> Enum.flat_map(&(&1["bases"] || [])) |> Enum.uniq()
    bases = if bases == [], do: "main", else: Enum.join(bases, " or ")

    reasons =
      count(items, "commits", "commit not in #{bases}", "commits not in #{bases}") ++
        count(items, "changes", "changed file", "changed files") ++
        if(Enum.any?(items, &(is_nil(&1["commits"]) or is_nil(&1["changes"]))),
          do: ["Git gave no answer"],
          else: []
        ) ++
        if(Enum.any?(items, &is_nil(&1["in_use"])), do: ["use is not known"], else: [])

    cond do
      in_use != [] -> {:in_use, in_use ++ reasons}
      reasons != [] -> {:check, reasons}
      true -> {:safe, []}
    end
  end

  defp count(items, field, one, many) do
    case sum(items, field) do
      0 -> []
      1 -> ["1 #{one}"]
      number -> ["#{number} #{many}"]
    end
  end

  defp group(items) do
    %{
      items: Enum.sort_by(items, &{-&1["kb"], &1["branch"]}),
      kb: sum(items, "kb"),
      build_kb: sum(items, "build_kb"),
      verdict: verdict(items)
    }
  end

  defp sum(items, field), do: items |> Enum.map(&(&1[field] || 0)) |> Enum.sum()

  defp disk do
    repositories = Workspace.sources()

    used = Disk.used_folders()
    config = Workspace.config()
    teams = config["linear"]["teams"]
    merged = Pulls.merged()

    items =
      for repository <- repositories,
          directory = Workspace.clone(repository),
          default = Workspace.default_branch(repository, directory, config),
          stages = Flow.stages(config, repository, default),
          pulls = safe(merged[String.downcase(repository)]),
          item <- Disk.items(directory, used, teams, stages, pulls),
          do: Map.put(item, "repository", repository)

    %{
      items: items,
      shared: Disk.shared(Application.fetch_env!(:koba, :shared_caches), repositories)
    }
  end

  defp safe(pulls), do: Enum.filter(pulls || [], & &1["place"].safe?)

  defp closed do
    with {:ok, github} <- closed_github(),
         {:ok, linear} <- closed_linear(),
         do: {:ok, github ++ linear}
  end

  defp closed_github do
    config = Workspace.config()

    Workspace.sources()
    |> Enum.filter(&Koba.Config.github_issues?(config, &1))
    |> Enum.reduce_while({:ok, []}, fn repository, {:ok, all} ->
      case Koba.GitHub.Client.closed(repository) do
        {:ok, tickets} ->
          {:cont, {:ok, all ++ Enum.map(tickets, &Map.put(&1, "repository", repository))}}

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
  end

  @doc """
  The Linear tickets whose end Koba must know, as `{repository, number}`: those on this disk, and
  those that an open pull request names. Linear can have thousands of other closed issues.
  """
  def linear(teams) do
    disk = for item <- Repo.get(Read, @id).disk["items"], is_binary(item["number"]), do: key(item)
    Enum.uniq(disk ++ Pulls.open_numbers(teams))
  end

  defp closed_linear do
    config = Workspace.config()
    pairs = linear(config["linear"]["teams"])
    numbers = pairs |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    case Trackers.closed(numbers, config) do
      {:ok, tickets} ->
        by_number = Map.new(tickets, &{&1["number"], &1})

        {:ok,
         for {repository, number} <- pairs,
             ticket = by_number[number] do
           Map.put(ticket, "repository", repository)
         end}

      {:error, :no_linear_key} ->
        {:ok, []}

      error ->
        error
    end
  end

  defp save(changes) do
    %Read{id: @id}
    |> struct!(changes)
    |> Repo.insert!(on_conflict: {:replace, Keyword.keys(changes)}, conflict_target: :id)
  end
end
