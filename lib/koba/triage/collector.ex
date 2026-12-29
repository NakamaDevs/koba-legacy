defmodule Koba.Triage.Collector do
  @moduledoc """
  Collects what is known about an event before a model reads it: the commits since the last good time, the
  issues with the same words, and the log. A program does this, and it only reads.

  All text is cleaned here. A key, a password, and an email address do not go to a model.
  """

  alias Koba.{Config, Trusted, Workspace}
  alias Koba.Tasks.Checks
  alias Koba.Triage.GitHub

  @common ~w(the and for with from that this fails fail failed failure error errors check checks issue
             github actions koba new has not test tests workflow main master triage when then does)

  @doc "The data of one event for the model, as a map that JSON can have."
  def collect(event, config \\ Workspace.config()) do
    detail = event.detail || %{}
    since = detail[:good_at] || DateTime.to_iso8601(DateTime.add(event.first_at, -1, :day))

    %{
      project: event.project || event.repository,
      sources: event.sources,
      problem: clean(event.title),
      text: clean(event.text),
      place: event.place,
      version: event.version,
      first_time: event.first_at,
      last_time: event.last_at,
      times: event.count,
      last_good_time: detail[:good_at],
      commits_since_the_last_good_time: list(GitHub.commits(event.repository, since)),
      similar_issues: similar(event, config),
      log: clean(detail[:log])
    }
  end

  @doc "The issues of the repository with the same words, from accounts that are input, without the event itself."
  def similar(event, config) do
    own = (event.detail || %{})[:issue]
    trusted = Trusted.list(config, event.repository)

    with true <- Config.find(config, event.repository)["github_issues"] != false,
         [_ | _] = words <- words(event.text || event.title),
         {:ok, issues} <- GitHub.search(event.repository, words) do
      for issue <- issues,
          issue.number != own,
          trusted == nil or Trusted.trusted?(trusted, issue.author, issue.author_kind),
          do: %{
            number: issue.number,
            title: clean(issue.title),
            state: issue.state,
            url: issue.url
          }
    else
      _ -> []
    end
  end

  @doc "The words of a text that say most about it."
  def words(text) do
    text
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^a-z_]+/, " ")
    |> String.split(" ", trim: true)
    |> Enum.filter(&(String.length(&1) > 3 and &1 not in @common))
    |> Enum.uniq()
    |> Enum.sort_by(&(-String.length(&1)))
    |> Enum.take(4)
  end

  @doc "Removes keys, and email addresses."
  def clean(nil), do: nil

  def clean(text) do
    text
    |> Checks.clean()
    |> String.replace(~r/[\w.+-]+@[\w-]+(\.[\w-]+)+/, "[email removed]")
  end

  defp list({:ok, lines}), do: Enum.map(lines, &clean/1)
  defp list(_error), do: []
end
