defmodule Koba.Trusted do
  @moduledoc """
  Which accounts are input. `koba.json` has one list for each GitHub organization, and each repository of the
  organization uses it. The list comes from the owner. A ticket, a repository, or an agent cannot make it longer.

  For a repository with a list, Koba leaves out each comment of another account before a rule, a file, a prompt,
  or a page reads it. A comment without an account is left out. An app is left out unless the owner permits it.
  A ticket whose author is not on the list does not start. An organization without a list has no filter, and the
  pages say that.

  Linear has no list of names. A member of the workspace is trusted, and an app or a person outside is not.
  """

  alias Koba.Tickets.Issue

  @none "(no account)"

  @doc "The list of the organization of a repository: `%{accounts:, apps:}` in lower case, or nil without one."
  def list(config, repository) do
    owner = repository |> to_string() |> String.split("/") |> hd() |> String.downcase()

    Enum.find_value(config["trusted"] || %{}, fn {name, list} ->
      if String.downcase(name) == owner do
        %{accounts: names(list["accounts"]), apps: names(list["apps"])}
      end
    end)
  end

  defp names(list), do: MapSet.new(list || [], &(&1 |> String.downcase() |> app_name()))

  # GitHub shows an app as "name[bot]" in one place and as "name" in another.
  defp app_name(name), do: String.replace_suffix(name, "[bot]", "")

  @doc """
  If a text of this account is input. `kind` is `:user` or `:app` of GitHub, `:member` of Linear, or `:unknown`.
  The comparison ignores upper and lower case, as GitHub does. A similar name does not pass.
  """
  def trusted?(_list, nil, _kind), do: false
  def trusted?(_list, _author, :unknown), do: false
  def trusted?(_list, _author, :member), do: true
  def trusted?(list, author, :app), do: app_name(String.downcase(author)) in list.apps
  def trusted?(list, author, :user), do: String.downcase(author) in list.accounts
  def trusted?(_list, _author, _kind), do: false

  @doc """
  An issue with only the comments of trusted accounts. `omitted` then has the number and the accounts of the
  others, and never their text. Without a list, the issue stays as it is and `omitted` is nil.
  """
  def filter(%Issue{} = issue, config, repository) do
    case list(config, repository) do
      nil ->
        issue

      list ->
        {kept, omitted} = comments(issue.comments, list)
        %{issue | comments: kept, omitted: omitted}
    end
  end

  @doc "The comments to keep, and `%{\"count\" =>, \"accounts\" =>}` for the others."
  def comments(comments, nil), do: {comments, nil}

  def comments(comments, list) do
    {kept, out} =
      Enum.split_with(
        comments,
        &trusted?(list, Map.get(&1, :author), Map.get(&1, :kind) || :unknown)
      )

    accounts = out |> Enum.map(&(Map.get(&1, :author) || @none)) |> Enum.uniq() |> Enum.sort()
    {kept, %{"count" => length(out), "accounts" => accounts}}
  end

  @doc "One sentence for a page or a file about the comments that Koba left out, or nil when there are none."
  def omitted_text(%{"count" => count, "accounts" => accounts}) when count > 0 do
    word = if count == 1, do: "comment", else: "comments"

    "Koba left out #{count} #{word} of accounts that are not trusted: #{Enum.join(accounts, ", ")}."
  end

  def omitted_text(_none), do: nil

  @doc """
  If a run can start for this ticket: `:ok`, or `{:error, text}` when its author is not trusted. `ticket` has
  `author` and `author_kind`, as text or atoms. Without them, `read` gives them: a function without arguments
  that answers `{:ok, %{author:, author_kind:}}`.
  """
  def may_start(config, repository, ticket, read \\ fn -> {:error, :no_read} end) do
    case list(config, repository) do
      nil ->
        :ok

      list ->
        case author(ticket) || author(with({:ok, found} <- read.(), do: found)) do
          {author, kind} ->
            if trusted?(list, author, kind),
              do: :ok,
              else:
                {:error,
                 "The author of this ticket, #{author || @none}, is not a trusted account of this organization, " <>
                   "so Koba does not start it. Read the ticket, and make your own ticket if the work is good."}

          nil ->
            {:error,
             "Koba does not know the author of this ticket, so it does not start it. Read the tickets again."}
        end
    end
  end

  defp author(%{author_kind: kind} = ticket) when kind not in [nil, ""],
    do: {Map.get(ticket, :author), kind(kind)}

  defp author(_other), do: nil

  defp kind(kind) when is_atom(kind), do: kind
  defp kind("user"), do: :user
  defp kind("app"), do: :app
  defp kind("member"), do: :member
  defp kind(_other), do: :unknown

  @doc "The GitHub organizations of these repositories that have no list, in the order of their names."
  def without_list(config, repositories) do
    for repository <- repositories,
        list(config, repository) == nil,
        uniq: true,
        do: repository |> String.split("/") |> hd()
  end

  @doc "The words for the kind of an account of GitHub: a `Bot` is an app."
  def github_kind(%{"__typename" => "Bot"}), do: :app
  def github_kind(%{"login" => "" <> _}), do: :user
  def github_kind(_none), do: :unknown
end
