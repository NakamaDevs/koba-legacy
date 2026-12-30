defmodule Koba.ReleaseHistory do
  @moduledoc """
  The releases of the repositories over time, with the tickets of each one. Koba reads the GitHub Releases of a
  repository. Without one, it reads the tags that match the `production_tag` of its `flow`. The changes of a release
  come from the clone on this computer and from the pull requests that Koba already knows. Koba only reads: it makes
  no release and no tag here. `Koba.Releases` has the release tasks of the queue.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Config, Flow, Observer, Pulls, Repo, Workspace}
  alias Koba.GitHub.Client
  alias Koba.ReleaseHistory.{Changes, Release}

  require Logger

  @topic "release_history"
  # The newest releases of one repository that Koba keeps current.
  @newest 30
  @kinds ~w(new fixed other)

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)

  ## The read

  @doc "The repositories that Koba reads: each one with a clone here, and each one with new work on GitHub."
  def sources do
    (Map.keys(Workspace.clones()) ++ Pulls.sources())
    |> Enum.uniq_by(&String.downcase/1)
    |> Enum.sort()
  end

  @doc "Reads the releases of these repositories. Gives the number of repositories that GitHub did not answer for."
  def observe(repositories \\ sources(), read \\ &Client.releases/1) do
    config = Workspace.config()

    failed =
      Enum.count(repositories, fn repository ->
        try do
          read(repository, config, read) != :ok
        rescue
          error ->
            Logger.warning(
              "Koba could not read the releases of a repository. #{Exception.message(error)}"
            )

            true
        end
      end)

    Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :releases_read)
    failed
  end

  defp read(repository, config, read) do
    with true <- repository =~ ~r{\A[^/\s]+/[^/\s]+\z},
         {:ok, %{releases: releases, tags: tags}} <- read.(repository) do
      found =
        if releases == [],
          do: {"tag", by_pattern(tags, pattern(config, repository))},
          else: {"release", releases}

      save(repository, found, config)
    else
      _ -> :error
    end
  end

  @doc "The tag pattern of a repository: its own `production_tag`, or the one of the workspace, or nil."
  def pattern(config, repository) do
    config
    |> Flow.stages(repository)
    |> Enum.find_value(&(&1["kind"] == "production" && &1["name"]))
  end

  @doc "The tags that match a pattern such as `v*`. Without a pattern, no tag is a release."
  def by_pattern(_tags, nil), do: []

  def by_pattern(tags, pattern) do
    regex =
      pattern
      |> Regex.escape()
      |> String.replace("\\*", ".*")
      |> then(&Regex.compile!("\\A" <> &1 <> "\\z"))

    Enum.filter(tags, &(&1.tag =~ regex))
  end

  defp save(repository, {source, found}, config) do
    folder = Workspace.clone(repository)
    teams = config["linear"]["teams"] || []
    pulls = Pulls.merged_in(repository)
    known = Map.new(of_repository(repository), &{&1.tag, &1})

    sorted =
      found
      |> Enum.filter(&(&1.commit && &1.at))
      |> Enum.sort_by(& &1.at, :desc)

    newest = Enum.take(sorted, @newest)
    before = Enum.drop(sorted, 1)

    for {release, index} <- Enum.with_index(newest) do
      previous = Enum.at(before, index)
      old = known[release.tag]

      unless old && old.commit == release.commit && old.incomplete == [] &&
               old.previous == (previous && previous.tag) do
        changes =
          Changes.read(
            folder,
            repository,
            previous && previous.commit,
            release.commit,
            pulls,
            teams
          )

        put(
          old,
          repository,
          %{
            tag: release.tag,
            name: release.name || release.tag,
            url: release.url,
            source: source,
            commit: release.commit,
            previous: previous && previous.tag,
            published_at: time(release.at)
          },
          changes,
          repository
        )
      end
    end

    waits(repository, folder, List.first(sorted), known[""], pulls, teams, config)
    :ok
  end

  # The work on the default branch after the newest release.
  defp waits(_repository, nil, _newest, _old, _pulls, _teams, _config), do: :ok
  defp waits(_repository, _folder, nil, _old, _pulls, _teams, _config), do: :ok

  defp waits(repository, folder, newest, old, pulls, teams, config) do
    branch = Workspace.default_branch(repository, folder, config)

    changes =
      Changes.read(
        folder,
        repository,
        newest.commit,
        "refs/remotes/origin/#{branch}",
        pulls,
        teams
      )

    put(
      old,
      repository,
      %{
        tag: "",
        name: "Waits for a release",
        url: nil,
        source: "waits",
        commit: nil,
        previous: newest.tag,
        published_at: nil
      },
      changes,
      repository
    )
  end

  defp put(old, repository, fields, %{changes: changes, incomplete: incomplete}, repository) do
    {tickets, pulls, other} = sort(repository, changes)

    fields =
      Map.merge(fields, %{
        repository: repository,
        tickets: tickets,
        pulls: pulls,
        other: other,
        incomplete: incomplete,
        read_at: DateTime.utc_now(:second)
      })

    (old || %Release{}) |> Ecto.Changeset.change(fields) |> Repo.insert_or_update!()
  end

  # The tickets with their changes, the pull requests, and the changes without a ticket.
  defp sort(repository, changes) do
    numbers = changes |> Enum.flat_map(& &1.tickets) |> Enum.uniq()
    facts = facts(repository, numbers)

    tickets =
      for number <- numbers do
        mine = Enum.filter(changes, &(number in &1.tickets))
        fact = facts[number] || %{}
        labels = fact[:labels] || []

        %{
          "number" => number,
          "title" => fact[:title] || hd(mine).title,
          "url" => fact[:url],
          "kind" => kind(mine, labels),
          "area" => area(labels, fact[:parts] || [], mine, fact[:project]),
          "pulls" => for(%{pull: %{} = pull} <- mine, uniq: true, do: pull["number"]),
          "labels" => labels,
          "titles" => mine |> Enum.map(& &1.title) |> Enum.uniq()
        }
      end

    pulls =
      for %{pull: %{} = pull} = change <- changes, uniq: true do
        Map.put(pull, "tickets", change.tickets)
      end

    other =
      for %{tickets: []} = change <- changes do
        %{
          "commit" => change.commit,
          "title" => change.title,
          "kind" => change.kind,
          "area" => change.scope,
          "pull" => change.pull && change.pull["number"]
        }
      end

    {tickets, pulls, other}
  end

  # What Koba already knows about the tickets, and the labels of the issues from GitHub.
  defp facts(repository, numbers) do
    github = for number <- numbers, number =~ ~r/\A\d+\z/, do: String.to_integer(number)

    labels =
      case Client.labels(repository, github, Application.get_env(:koba, :tracker_options, [])) do
        {:ok, found} -> found
        _ -> %{}
      end

    for number <- numbers, into: %{} do
      key = if number =~ ~r/\A\d+\z/, do: String.to_integer(number), else: number
      label = labels[key] || %{}

      saved =
        case saved(repository, key) do
          {:ok, ticket} ->
            %{
              title: ticket.title,
              url: ticket.url,
              parts: ticket.parts,
              labels: ticket.labels,
              project: ticket.project
            }

          _ ->
            %{}
        end

      {number, Map.merge(saved, label, fn _key, old, new -> new || old end)}
    end
  end

  defp saved(repository, number) do
    Observer.ticket(repository, number)
  rescue
    _ -> :error
  catch
    :exit, _ -> :error
  end

  # A fix of one change does not make new work a correction.
  defp kind(changes, labels) do
    kinds = Enum.map(changes, & &1.kind)

    cond do
      "new" in kinds -> "new"
      "fixed" in kinds or Enum.any?(labels, &(String.downcase(&1) == "bug")) -> "fixed"
      true -> "other"
    end
  end

  # The order of the sources, from the most exact one: the label `component:*` of GitHub or of Linear, then the line
  # `Parts:` of the ticket, then the scope of a commit, then the project of Linear. Koba does not guess, so the area
  # can be nil. See `docs/specs/k100-release-timeline.md`.
  defp area(labels, parts, changes, project) do
    Enum.find_value(labels, fn label ->
      with "component:" <> name <- String.downcase(label), do: String.trim(name), else: (_ -> nil)
    end) || List.first(parts) || Enum.find_value(changes, & &1.scope) || project
  end

  defp time(text) do
    case DateTime.from_iso8601(text) do
      {:ok, time, _offset} -> DateTime.truncate(time, :second)
      _ -> nil
    end
  end

  ## What the pages read

  def kinds, do: @kinds

  @doc "The rows of a repository, also the one that waits."
  def of_repository(repository) do
    key = String.downcase(repository)
    Repo.all(from(r in Release, where: fragment("lower(?)", r.repository) == ^key))
  end

  @doc """
  The releases, the newest first. `filters` can have `"repository"`, and `"from"` and `"to"` as days of the owner
  (`Date` or text).
  """
  def list(filters \\ %{}) do
    from(r in Release,
      where: r.source != "waits",
      order_by: [desc: r.published_at, asc: r.repository]
    )
    |> Repo.all()
    |> filter(filters)
  end

  @doc "The work of each repository that is on the default branch and waits for a release."
  def waiting(filters \\ %{}) do
    from(r in Release, where: r.source == "waits", order_by: r.repository)
    |> Repo.all()
    |> Enum.filter(&(&1.tickets != [] or &1.other != []))
    |> filter(Map.take(filters, ["repository"]))
  end

  defp filter(rows, filters) do
    name = String.downcase(to_string(filters["repository"] || ""))
    {from, to} = {day(filters["from"]), day(filters["to"])}

    Enum.filter(rows, fn row ->
      date = row.published_at && local_date(row.published_at)

      (name == "" or String.downcase(row.repository) == name) and
        (from == nil or date == nil or Date.compare(date, from) != :lt) and
        (to == nil or date == nil or Date.compare(date, to) != :gt)
    end)
  end

  defp day(%Date{} = date), do: date

  defp day(text) when is_binary(text) do
    case Date.from_iso8601(text) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp day(_other), do: nil

  @doc "The repositories that have a release or work that waits."
  def repositories do
    Repo.all(from(r in Release, distinct: true, select: r.repository, order_by: r.repository))
  end

  @doc "When Koba last read a release, or nil."
  def read_at, do: Repo.one(from(r in Release, select: max(r.read_at)))

  @doc "The releases by day, in the time zone of this computer, the newest day first."
  def days(releases) do
    releases
    |> Enum.group_by(&local_date(&1.published_at))
    |> Enum.sort_by(&elem(&1, 0), {:desc, Date})
  end

  @doc """
  The changes of these releases in groups, by `"repository"` or by `"area"`. Each group is `{name, entries}`, and
  an entry is `{release, ticket or other change}`. A change without an area is in the group nil, at the end.
  """
  def groups(releases, "area") do
    releases
    |> Enum.flat_map(fn release ->
      for change <- release.tickets ++ release.other, do: {change["area"], {release, change}}
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort_by(fn {area, _} -> {area == nil, area} end)
  end

  def groups(releases, _repository) do
    releases
    |> Enum.group_by(& &1.repository)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {name, rows} ->
      {name,
       for(release <- rows, change <- release.tickets ++ release.other, do: {release, change})}
    end)
  end

  @doc "The day of a time on this computer, which is the computer of the owner."
  def local_date(%DateTime{} = time) do
    time
    |> DateTime.to_naive()
    |> NaiveDateTime.to_erl()
    |> :calendar.universal_time_to_local_time()
    |> elem(0)
    |> Date.from_erl!()
  end

  @doc """
  The first release that has a ticket: `{:released, release}`, `:waits` when its work is on the default branch,
  `:none` when no release has it yet, or `:unknown` before the first read of the repository.
  """
  def first(repository, number) do
    number = to_string(number)
    rows = of_repository(repository)
    has? = fn row -> Enum.any?(row.tickets, &(&1["number"] == number)) end

    released =
      rows
      |> Enum.filter(&(&1.source != "waits" and has?.(&1)))
      |> Enum.min_by(& &1.published_at, DateTime, fn -> nil end)

    cond do
      released -> {:released, released}
      rows == [] -> :unknown
      Enum.any?(rows, &(&1.source == "waits" and has?.(&1))) -> :waits
      true -> :none
    end
  end

  @doc "If this repository is public, so a page can show its links."
  def configured?(repository), do: Config.find(Workspace.config(), repository) != nil
end
