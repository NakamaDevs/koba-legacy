defmodule Koba.People do
  @moduledoc """
  What is assigned to each person, what is new, and what waits too long. See issue 48.

  `koba.json` has the people: a name, the name in GitHub, and the name in Linear. The first one is the owner.
  Without a list, the only person is the owner: the person of the sign-in that Koba uses. A person who is not
  in the list has no group.

  An item is an open issue with this assignee, a pull request with this assignee, a review request, or a pull
  request of this person that waits for a review. An item that is in GitHub and in Linear is there one time.
  Koba only reads here. It assigns nobody.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Observer, Repo, Trackers, Workspace}
  alias Koba.People.Look

  @checks ~w(new stale review unassigned busy)
  @stale_days 7
  @review_days 2
  @busy 5
  @you "You"

  @doc "The checks, in the order of the page, each with its words."
  def checks do
    [
      {"new", "New since the last look"},
      {"stale", "Assigned, and no change for #{@stale_days} days"},
      {"review", "A review request without an answer for #{@review_days} days"},
      {"unassigned", "In work, but without an assignee"},
      {"busy", "Assigned to a person who has more than #{@busy} open tickets in work"}
    ]
  end

  @doc "The people of the file. Without a list, it is only the owner."
  def list(config \\ Workspace.config()) do
    case config["people"] || [] do
      [] -> [%{"name" => @you, "github" => nil, "linear" => nil}]
      people -> Enum.map(people, &Map.merge(%{"github" => nil, "linear" => nil}, &1))
    end
  end

  @doc "The first person of the list."
  def owner(config \\ Workspace.config()), do: hd(list(config))

  @doc "Which checks are on."
  def on(config \\ Workspace.config()) do
    set = config["people_checks"] || %{}
    for name <- @checks, set[name] != false, into: MapSet.new(), do: name
  end

  @doc """
  All for the page: the group of each person, the tickets in work without an assignee, when Koba read, in how
  many repositories, and each problem of a read. With a problem, the page must not say "nothing".
  """
  def report(now \\ DateTime.utc_now(:second)) do
    config = Workspace.config()
    on = on(config)
    reads = Observer.reads()
    tickets = for read <- reads, ticket <- read.tickets, do: {read.name, ticket}
    pulls = Koba.Pulls.open_index() |> Map.values() |> Enum.concat() |> Enum.uniq_by(& &1["url"])
    looks = Map.new(Repo.all(Look), &{&1.person, &1})
    people = list(config)

    groups =
      for {person, index} <- Enum.with_index(people) do
        owner? = index == 0
        look = looks[person["name"]]
        items = items(person, owner?, tickets, pulls)
        in_work = Enum.count(items, &(&1.kind == :issue and &1.in_work?))
        busy? = "busy" in on and in_work > @busy
        items = Enum.map(items, &flags(&1, look, on, busy?, now))

        %{
          name: person["name"],
          owner?: owner?,
          items: Enum.sort_by(items, &{&1.flags == [], &1.repository, to_string(&1.number)}),
          new: Enum.count(items, &(:new in &1.flags)),
          late: Enum.count(items, &(:stale in &1.flags or :review in &1.flags)),
          in_work: in_work,
          busy?: busy?,
          looked_at: look && look.looked_at
        }
      end

    %{
      people: groups,
      unassigned: if("unassigned" in on, do: unassigned(tickets), else: []),
      checks: on,
      checked_at: reads |> Enum.map(& &1.read_at) |> Enum.min(DateTime, fn -> nil end),
      repositories: length(reads),
      problems: problems(config)
    }
  end

  @doc "Only the owner, for Home: what is new or waits too long, and the other fields of `report/1`."
  def home(now \\ DateTime.utc_now(:second)) do
    report = report(now)
    owner = hd(report.people)

    %{
      name: owner.name,
      items: Enum.filter(owner.items, &(&1.flags != [])),
      assigned: length(owner.items),
      checked_at: report.checked_at,
      repositories: report.repositories,
      problems: report.problems
    }
  end

  @doc """
  The sentence for a person with no item. It says "nothing" only when each tracker answered. With a problem, it
  is nil, and the page shows the problems.
  """
  def nothing(%{problems: [_ | _]}, _owner?), do: nil

  def nothing(report, owner?) do
    who = if owner?, do: "you", else: "this person"

    time =
      if report.checked_at,
        do: " Checked at #{clock(report.checked_at)}",
        else: " Koba did not read yet"

    count = report.repositories
    word = if count == 1, do: "repository", else: "repositories"
    "Nothing is assigned to #{who}.#{time} in #{count} #{word}."
  end

  defp clock(time) do
    local = Koba.Tasks.Schedule.to_local(time)
    Calendar.strftime(local, "%H:%M")
  rescue
    _ -> Calendar.strftime(time, "%H:%M UTC")
  end

  # A read that failed, or a tracker without a key. Each one can hide an item.
  defp problems(config) do
    failed =
      for failure <- Observer.failures(),
          do: "Koba could not read #{failure.repository}. Its items can be old or missing."

    key =
      if Trackers.key_missing?(config),
        do: ["Koba has no key for Linear, so the items of Linear are not here."],
        else: []

    failed ++ key
  end

  @doc "The owner looked: each item of now is seen. Call it after `report/1`, which says what was new."
  def look(report, now \\ DateTime.utc_now(:second)) do
    for group <- report.people do
      keys = Enum.map(group.items, & &1.key)

      Repo.insert!(%Look{person: group.name, looked_at: now, seen: keys, told: keys},
        on_conflict: {:replace, [:looked_at, :seen]},
        conflict_target: :person
      )
    end

    :ok
  end

  @doc """
  After a read of the tickets: one notification for all new items of the owner. The first call only keeps what
  is there, so that Koba does not tell old items. A read that failed tells nothing about what it cannot see.
  """
  def notify(now \\ DateTime.utc_now(:second)) do
    if "new" in on() do
      report = report(now)
      owner = hd(report.people)
      keys = Enum.map(owner.items, & &1.key)
      look = Repo.get(Look, owner.name)

      case look do
        nil ->
          Repo.insert!(%Look{person: owner.name, looked_at: now, seen: keys, told: keys},
            on_conflict: :nothing
          )

          :ok

        look ->
          known = MapSet.new(look.told ++ look.seen)
          new = Enum.reject(owner.items, &(&1.key in known))

          if new != [] do
            Koba.Notices.people(
              new_text(new),
              Enum.map_join(new, ",", & &1.key) |> String.slice(0, 250)
            )

            Repo.update_all(from(l in Look, where: l.person == ^owner.name),
              set: [told: Enum.uniq(look.told ++ keys)]
            )
          end

          {:ok, length(new)}
      end
    else
      :ok
    end
  end

  defp new_text([one]), do: "New for you: #{line(one)}."

  defp new_text(new) do
    shown = new |> Enum.take(5) |> Enum.map_join("; ", &line/1)
    more = length(new) - 5

    "#{length(new)} new items for you: #{shown}#{if more > 0, do: ", and #{more} more", else: ""}."
  end

  defp line(item),
    do: "#{words(item.kind)} #{reference(item)} #{item.title}" |> String.slice(0, 120)

  @doc "The words for the kind of an item."
  def words(:issue), do: "Ticket"
  def words(:pull), do: "Pull request"
  def words(:review), do: "Review request"
  def words(:waits), do: "Your pull request waits for a review"

  @doc "The words for a flag."
  def flag(:new), do: "New"
  def flag(:stale), do: "No change for #{@stale_days} days"
  def flag(:review), do: "Waits #{@review_days} days for your review"
  def flag(:busy), do: "More than #{@busy} tickets in work"

  def reference(%{number: number}) when is_integer(number), do: "##{number}"
  def reference(%{number: number}), do: to_string(number)

  ## The items of a person

  defp items(person, owner?, tickets, pulls) do
    issues =
      for {repository, ticket} <- tickets, assigned?(ticket, person, owner?) do
        %{
          key: "issue:#{String.downcase(repository)}##{ticket.number}",
          kind: :issue,
          repository: repository,
          number: ticket.number,
          title: ticket.title,
          url: ticket.url,
          status: ticket.board_status,
          in_work?: ticket.board_status == "In Progress",
          updated_at: ticket.updated_at,
          links: Enum.map(ticket.links, &String.downcase/1)
        }
      end

    # A pull request of a ticket that the person already has is the same work, so it is there one time.
    here = MapSet.new(issues, &"#{String.downcase(&1.repository)}##{&1.number}")
    linked = issues |> Enum.flat_map(& &1.links) |> MapSet.new()

    same? = fn pull ->
      String.downcase(pull["url"]) in linked or
        Enum.any?(pull["closes"] || [], &(String.downcase(&1) in here))
    end

    from_pulls =
      for pull <- pulls,
          kind <- kinds(pull, person, owner?),
          not (kind == :pull and same?.(pull)) do
        %{
          key: "#{kind}:#{String.downcase(pull["repository"])}##{pull["number"]}",
          kind: kind,
          repository: pull["repository"],
          number: pull["number"],
          title: pull["title"],
          url: pull["url"],
          status: if(pull["draft"], do: "Draft", else: "Open"),
          in_work?: false,
          updated_at: time(pull["updated_at"]),
          links: []
        }
      end

    issues ++ from_pulls
  end

  defp assigned?(ticket, person, owner?) do
    names = Enum.map(ticket.assignees || [], &String.downcase/1)

    name =
      if is_integer(ticket.number), do: person["github"], else: person["linear"] || person["name"]

    cond do
      # Koba knows the owner by the sign-in, also without a name in the file. An issue of Linear has one assignee.
      owner? and ticket.assigned == :me and (name == nil or not is_integer(ticket.number)) -> true
      name == nil -> false
      true -> String.downcase(name) in names
    end
  end

  # What a pull request is for a person: assigned, a review request, or the own one that waits for a review.
  defp kinds(pull, person, owner?) do
    name = person["github"] && String.downcase(person["github"])

    is? = fn account ->
      (owner? and name == nil and account["me"] == true) or
        (name != nil and String.downcase(account["login"]) == name)
    end

    author? =
      (owner? and name == nil and pull["author_me"] == true) or
        (name != nil and String.downcase(pull["author"] || "") == name)

    reviewers = pull["reviewers"] || []

    [
      Enum.any?(pull["assignees"] || [], is?) && :pull,
      Enum.any?(reviewers, is?) && :review,
      (author? and pull["draft"] != true and
         (reviewers != [] or pull["review"] == "REVIEW_REQUIRED")) &&
        :waits
    ]
    |> Enum.filter(& &1)
  end

  defp flags(item, look, on, busy?, now) do
    old? = fn days ->
      item.updated_at != nil and DateTime.diff(now, item.updated_at, :day) >= days
    end

    flags = [
      ("new" in on and look != nil and item.key not in look.seen) && :new,
      ("stale" in on and item.kind in [:issue, :pull] and old?.(@stale_days)) && :stale,
      ("review" in on and item.kind == :review and old?.(@review_days)) && :review,
      (busy? and item.kind == :issue and item.in_work?) && :busy
    ]

    Map.put(item, :flags, Enum.filter(flags, & &1))
  end

  defp unassigned(tickets) do
    for {repository, ticket} <- tickets,
        ticket.board_status == "In Progress",
        ticket.assigned == :nobody do
      %{
        key: "issue:#{String.downcase(repository)}##{ticket.number}",
        kind: :issue,
        repository: repository,
        number: ticket.number,
        title: ticket.title,
        url: ticket.url,
        status: ticket.board_status,
        updated_at: ticket.updated_at,
        flags: []
      }
    end
  end

  defp time("" <> text) do
    case DateTime.from_iso8601(text) do
      {:ok, time, _} -> time
      _ -> nil
    end
  end

  defp time(_other), do: nil
end
