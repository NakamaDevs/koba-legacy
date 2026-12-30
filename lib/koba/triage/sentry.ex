defmodule Koba.Triage.Sentry do
  @moduledoc """
  Reads the open issues of Sentry, or of a server with the same interface, for `Koba.Triage.Sources`. It only
  reads. See issues 12 and 165.

  The settings are in the environment of Koba, and never in a repository:

  - `SENTRY_AUTH_TOKEN`: a token that can read the issues of the organization. Without it, the source is off.
  - `SENTRY_ORG`: the short name of the organization. Without it, the source is off.
  - `SENTRY_URL`: the address of another server with the interface of Sentry. Optional.
  - `SENTRY_PROJECTS`: `project=owner/name` pairs with a comma between them. Optional. Without a pair, a
    project of Sentry belongs to the repository of `koba.json` with the same short name.

  An issue of a project without a repository in `koba.json` gives no event. The text of an issue is data.
  """

  alias Koba.Outside
  alias Koba.Triage.Event

  @most 100
  # A warning or a message of Sentry is no failure.
  @levels ~w(error fatal)

  @doc "`:on`, or `{:off, text}` with what is missing, for the page."
  def status do
    cond do
      Outside.simulated?() ->
        {:off, "Sentry is off: the outside world is simulated."}

      token() == nil ->
        {:off, "Sentry is off: Koba has no SENTRY_AUTH_TOKEN in its environment."}

      organization() == nil ->
        {:off, "Sentry is off: Koba has no SENTRY_ORG in its environment."}

      true ->
        :on
    end
  end

  @doc "The words of `status/0` for a page."
  def text do
    case status() do
      :on -> "Sentry is on, for the organization #{organization()}."
      {:off, text} -> text
    end
  end

  @doc "The open errors of Sentry as events, and the errors of the read: `{events, errors}`. Off gives nothing."
  def events(config) do
    with :on <- status(),
         {:ok, issues} <- issues() do
      {for(
         issue <- issues,
         issue["level"] in @levels,
         repository = repository(config, get_in(issue, ["project", "slug"])),
         do: event(repository, issue)
       ), []}
    else
      {:off, _text} -> {[], []}
      {:error, text} -> {[], ["Sentry: #{text}"]}
    end
  end

  defp issues do
    request =
      [
        url:
          Outside.given(:monitoring, System.get_env("SENTRY_URL")) <>
            "/api/0/organizations/#{organization()}/issues/",
        # -1 is "all projects" in Sentry.
        params: [query: "is:unresolved", project: -1, limit: @most, sort: "freq"],
        auth: {:bearer, token()},
        user_agent: "koba",
        receive_timeout: 20_000,
        retry: false
      ]
      |> Outside.new()
      |> Req.merge(Application.get_env(:koba, :sentry_options, []))

    case Req.get(request) do
      {:ok, %{status: 200, body: issues}} when is_list(issues) ->
        {:ok, Enum.filter(issues, &is_map/1)}

      {:ok, %{status: 200}} ->
        {:error, "Sentry gave an answer that Koba does not know"}

      {:ok, %{status: status}} when status in [401, 403] ->
        {:error, "Sentry refused the token (HTTP #{status})"}

      {:ok, %{status: 404}} ->
        {:error, "Sentry does not have this organization, or the token cannot see it"}

      {:ok, %{status: status}} ->
        {:error, "Sentry answered with status #{status}"}

      {:error, %Outside.Refused{message: message}} ->
        {:error, message}

      {:error, error} ->
        {:error, "No answer: " <> Exception.message(error)}
    end
  end

  # The title of Sentry is the kind of the error and its message. The same line is in the log of a failed
  # run, so the two sources give one fingerprint.
  defp event(repository, issue) do
    title = issue["title"] |> to_string() |> String.slice(0, 300)
    value = get_in(issue, ["metadata", "value"])

    %{
      repository: repository,
      source: "sentry",
      title: String.slice("Sentry has an error: #{title}", 0, 200),
      text: Enum.join(Enum.uniq(Enum.filter([title, value, issue["culprit"]], &text?/1)), "\n"),
      place: if(text?(issue["culprit"]), do: issue["culprit"]),
      version: nil,
      url: if(text?(issue["permalink"]), do: issue["permalink"]),
      count: count(issue["count"]),
      first_at: time(issue["firstSeen"]),
      last_at: time(issue["lastSeen"]),
      fingerprint: Event.fingerprint(repository, title),
      detail: %{}
    }
  end

  defp text?(value), do: is_binary(value) and value != ""

  # Sentry gives the number as text.
  defp count(count) when is_integer(count) and count > 0, do: count

  defp count("" <> count) do
    case Integer.parse(count) do
      {number, _} when number > 0 -> min(number, 2_000_000_000)
      _ -> 1
    end
  end

  defp count(_count), do: 1

  defp time("" <> text) do
    case DateTime.from_iso8601(text) do
      {:ok, time, _} -> DateTime.truncate(time, :second)
      _ -> DateTime.utc_now(:second)
    end
  end

  defp time(_), do: DateTime.utc_now(:second)

  # The name in `koba.json` of the repository of a project of Sentry, or nil.
  defp repository(_config, slug) when not is_binary(slug), do: nil

  defp repository(config, slug) do
    slug = String.downcase(slug)
    names = for entry <- config["repositories"], do: entry["repository"]
    lower = Map.new(names, &{String.downcase(&1), &1})

    case pairs()[slug] do
      nil ->
        Enum.find(names, &(&1 |> String.split("/") |> List.last() |> String.downcase() == slug))

      name ->
        lower[name]
    end
  end

  defp pairs do
    for pair <- String.split(System.get_env("SENTRY_PROJECTS") || "", ",", trim: true),
        [slug, name] <- [String.split(String.trim(pair), "=", parts: 2)],
        into: %{},
        do: {String.downcase(String.trim(slug)), String.downcase(String.trim(name))}
  end

  defp token, do: variable("SENTRY_AUTH_TOKEN")

  defp organization do
    case variable("SENTRY_ORG") do
      "" <> name -> if name =~ ~r/\A[\w.-]+\z/, do: name
      nil -> nil
    end
  end

  defp variable(name) do
    case System.get_env(name) do
      # Only the start script reads a reference of 1Password.
      "op://" <> _ -> nil
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end
end
