defmodule Koba.ReleaseHistory.Changes do
  @moduledoc """
  The changes between two commits of a clone: the pull requests and the commits, with their tickets, their kind, and
  their area. Koba only reads Git here. It does not guess: a change without a ticket or without an area says so.
  """

  alias Koba.{Command, Pulls}
  alias Koba.Workspace.Local

  # More commits than this are not one release that a person reads.
  @most 500
  @subject ~r/\A(?<type>[a-z]+)(?:\((?<scope>[^)]+)\))?!?:\s*(?<title>.+)\z/

  @doc """
  Gives `%{changes: [...], incomplete: [texts]}`. A change has `title`, `kind`, `scope`, `tickets`, `pull`, and
  `commit`. `from` can be nil, when Koba does not know the release before.
  """
  def read(nil, _repository, _from, _to, _pulls, _teams),
    do: none("This computer has no clone of the repository, so Koba cannot read the changes.")

  def read(_folder, _repository, nil, _to, _pulls, _teams),
    do:
      none(
        "Koba cannot find the release before this one, so it does not know which changes are new."
      )

  def read(folder, repository, from, to, pulls, teams) do
    cond do
      not known?(folder, to) ->
        none("The clone on this computer does not have the commit of this release. Fetch it.")

      not known?(folder, from) ->
        none(
          "The clone on this computer does not have the commit of the release before. Fetch it."
        )

      true ->
        commits = log(folder, "#{from}..#{to}")
        pulls = for pull <- pulls, do: Map.put(pull, "repository", repository)

        incomplete =
          if length(commits) > @most,
            do: ["This release has more than #{@most} commits. Koba shows only the newest ones."],
            else: []

        %{
          changes: changes(folder, Enum.take(commits, @most), pulls, repository, teams),
          incomplete: incomplete
        }
    end
  end

  defp none(text), do: %{changes: [], incomplete: [text]}

  defp known?(folder, commit),
    do: match?({_, 0}, git(folder, ["cat-file", "-e", "#{commit}^{commit}"]))

  defp log(folder, range) do
    case git(folder, ["log", "--format=%H%x1f%P%x1f%s%x1f%b%x1e", "-n", "#{@most + 1}", range]) do
      {text, 0} ->
        for record <- String.split(text, "\x1e"),
            [sha, parents, subject, body] <- [String.split(String.trim_leading(record), "\x1f")] do
          %{sha: sha, merge?: String.contains?(parents, " "), subject: subject, body: body}
        end

      _ ->
        []
    end
  end

  defp changes(folder, commits, pulls, repository, teams) do
    by_commit =
      for pull <- pulls,
          sha <- [pull["merge_commit"], pull["head"]],
          sha,
          into: %{},
          do: {sha, pull}

    by_number = Map.new(pulls, &{&1["number"], &1})

    # The pull request of each commit, also of the commits that a merge brought.
    owners =
      Enum.reduce(commits, %{}, fn commit, owners ->
        pull = by_commit[commit.sha] || squashed(commit, by_number)

        cond do
          pull == nil -> owners
          commit.merge? -> Enum.into(inside(folder, commit.sha), owners, &{&1, pull})
          true -> Map.put(owners, commit.sha, pull)
        end
        |> Map.put(commit.sha, pull || owners[commit.sha])
      end)

    {with_pull, alone} = Enum.split_with(commits, &owners[&1.sha])

    of_pulls =
      for {pull, commits} <- Enum.group_by(with_pull, &owners[&1.sha]) do
        parsed = parse(pull["title"])
        named = Enum.flat_map(commits, &named(&1, teams))

        %{
          title: parsed.title,
          kind: parsed.kind,
          scope: parsed.scope || Enum.find_value(commits, &parse(&1.subject).scope),
          tickets: Enum.uniq(of_pull(pull, repository, teams) ++ named),
          pull: %{"number" => pull["number"], "title" => pull["title"], "url" => pull["url"]},
          commit: pull["merge_commit"] || hd(commits).sha
        }
      end

    of_commits =
      for commit <- alone, not commit.merge?, not version?(commit.subject) do
        parsed = parse(commit.subject)

        %{
          title: parsed.title,
          kind: parsed.kind,
          scope: parsed.scope,
          tickets: named(commit, teams),
          pull: nil,
          commit: commit.sha
        }
      end

    of_pulls ++ of_commits
  end

  # GitHub ends the first line of a squashed pull request with its number.
  defp squashed(commit, by_number) do
    with [_, number] <- Regex.run(~r/\(#(\d+)\)\s*\z/, commit.subject),
         do: by_number[String.to_integer(number)],
         else: (_ -> nil)
  end

  defp inside(folder, merge) do
    case git(folder, ["log", "--format=%H", "-n", "200", "#{merge}^1..#{merge}"]) do
      {text, 0} -> String.split(text, "\n", trim: true)
      _ -> []
    end
  end

  defp named(commit, teams), do: Local.tickets(commit.subject <> "\n" <> commit.body, teams)

  # The tickets that GitHub links to the pull request, and the ones in its branch and its title.
  defp of_pull(pull, repository, teams) do
    prefix = String.downcase(repository) <> "#"
    teams = Enum.map(teams, &String.downcase/1)

    for key <- Pulls.keys(pull), number = ticket(key, prefix, teams), uniq: true, do: number
  end

  defp ticket(key, prefix, teams) do
    cond do
      String.starts_with?(key, prefix) ->
        String.replace_prefix(key, prefix, "")

      key =~ ~r/\A[a-z][a-z\d]*-\d+\z/ and hd(String.split(key, "-")) in teams ->
        String.upcase(key)

      true ->
        nil
    end
  end

  # The commit of a version is not work of a ticket.
  defp version?(subject), do: subject =~ ~r/\A(chore|build)(\([^)]*\))?: release\b/i

  @doc "The kind, the scope, and the words of a first line such as `feat(web): add the page`."
  def parse(subject) do
    case Regex.named_captures(@subject, subject || "") do
      %{"type" => type, "scope" => scope, "title" => title} ->
        %{kind: kind(type), scope: if(scope != "", do: scope), title: sentence(title)}

      nil ->
        %{kind: "other", scope: nil, title: subject || ""}
    end
  end

  defp kind("feat"), do: "new"
  defp kind("fix"), do: "fixed"
  defp kind(_type), do: "other"

  defp sentence(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp sentence(text), do: text

  defp git(folder, arguments),
    do: Command.run(["git", "--no-optional-locks", "-C", folder | arguments], timeout: 60)
end
