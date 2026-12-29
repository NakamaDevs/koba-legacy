defmodule Koba.Inbox.Adapter do
  @moduledoc """
  Reads the newest messages of a source. Each adapter only reads: it sends nothing, marks nothing as read,
  and changes nothing in the source. Each address comes from `Koba.Outside`. See #143.

  A message is a map with `:reference`, `:title`, `:text`, `:sender`, and `:at`, and for some sources `:owner`
  and `:severity`. `:revoked` says that the source took the access away. Koba then stops the reads of this
  source until the owner turns it on again.
  """

  alias Koba.Inbox.Source
  alias Koba.Outside

  @kinds ~w(tracker slack mail monitoring)
  @most 50

  def kinds, do: @kinds

  @doc "What a source of this kind needs in its settings, with the words for the page."
  def fields("tracker"), do: [{"repository", "The repository as owner/name"}]
  def fields("slack"), do: [{"channel", "The ID of the channel"}]

  def fields("mail"),
    do: [
      {"address", "The address of the JMAP service"},
      {"account", "The ID of the JMAP account"}
    ]

  def fields("monitoring"),
    do: [{"organization", "The organization in Sentry"}, {"project", "The project in Sentry"}]

  def fields(_kind), do: []

  @doc "`{:ok, messages}`, `{:error, :revoked}`, or `{:error, text}`."
  def read(%Source{kind: "tracker"} = source) do
    repository = to_string(source.settings["repository"])

    if repository =~ ~r{\A[\w.-]+/[\w.-]+\z} do
      [url: Outside.url(:github_rest) <> "/repos/#{repository}/issues"]
      |> Keyword.merge(params: [state: "open", per_page: @most, sort: "updated"])
      |> ask(github_token(source))
      |> case do
        {:ok, issues} when is_list(issues) ->
          {:ok,
           for issue <- issues, issue["pull_request"] == nil do
             %{
               reference: "#{repository}##{issue["number"]}",
               title: issue["title"],
               text: issue["body"],
               sender: get_in(issue, ["user", "login"]),
               owner: get_in(issue, ["assignee", "login"]),
               at: issue["updated_at"]
             }
           end}

        other ->
          failed(other)
      end
    else
      {:error, "The source needs a repository as owner/name"}
    end
  end

  def read(%Source{kind: "slack"} = source) do
    [url: Outside.url(:slack) <> "/conversations.history"]
    |> Keyword.merge(params: [channel: to_string(source.settings["channel"]), limit: @most])
    |> ask(secret(source))
    |> case do
      {:ok, %{"ok" => true, "messages" => messages}} when is_list(messages) ->
        {:ok,
         for message <- messages, is_binary(message["ts"]) do
           %{
             reference: "#{source.settings["channel"]}:#{message["ts"]}",
             title: message["text"] |> to_string() |> String.split("\n") |> List.first(),
             text: message["text"],
             sender: message["user"] || message["username"],
             at: message["ts"]
           }
         end}

      {:ok, %{"ok" => false, "error" => error}}
      when error in ~w(token_revoked invalid_auth account_inactive not_authed token_expired) ->
        {:error, :revoked}

      {:ok, %{"ok" => false, "error" => error}} ->
        {:error, "Slack refused the read: #{String.slice(to_string(error), 0, 60)}"}

      other ->
        failed(other)
    end
  end

  # JMAP (RFC 8621): the newest mails of the account, with the subject, the sender, and a short preview.
  def read(%Source{kind: "mail"} = source) do
    account = to_string(source.settings["account"])

    body = %{
      using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
      methodCalls: [
        [
          "Email/query",
          %{
            accountId: account,
            sort: [%{property: "receivedAt", isAscending: false}],
            limit: @most
          },
          "a"
        ],
        [
          "Email/get",
          %{
            accountId: account,
            "#ids": %{resultOf: "a", name: "Email/query", path: "/ids"},
            properties: ~w(id subject from receivedAt preview)
          },
          "b"
        ]
      ]
    }

    address = Outside.given(:mail, source.settings["address"])

    if Koba.ServerMode.address?(address) do
      [url: address, method: :post, json: body]
      |> ask(secret(source))
      |> case do
        {:ok, %{"methodResponses" => responses}} when is_list(responses) ->
          mails =
            for ["Email/get", %{"list" => list}, _] <- responses, mail <- list, do: mail

          {:ok,
           for mail <- mails do
             %{
               reference: "mail:#{mail["id"]}",
               title: mail["subject"],
               text: mail["preview"],
               sender: get_in(mail, ["from", Access.at(0), "name"]),
               at: mail["receivedAt"]
             }
           end}

        other ->
          failed(other)
      end
    else
      {:error, "The source needs the address of a JMAP service with https://"}
    end
  end

  def read(%Source{kind: "monitoring"} = source) do
    %{"organization" => organization, "project" => project} =
      Map.merge(%{"organization" => "", "project" => ""}, source.settings)

    if organization =~ ~r/\A[\w.-]+\z/ and project =~ ~r/\A[\w.-]+\z/ do
      base = Outside.given(:monitoring, source.settings["address"])

      [url: base <> "/api/0/projects/#{organization}/#{project}/issues/"]
      |> Keyword.merge(params: [query: "is:unresolved", limit: @most])
      |> ask(secret(source))
      |> case do
        {:ok, issues} when is_list(issues) ->
          {:ok,
           for issue <- issues do
             %{
               reference: "#{organization}/#{project}:#{issue["id"]}",
               title: issue["title"],
               text: Enum.join(Enum.reject([issue["culprit"], issue["level"]], &is_nil/1), "\n"),
               sender: "monitoring",
               owner: get_in(issue, ["assignedTo", "name"]),
               severity: level(issue["level"]),
               at: issue["lastSeen"]
             }
           end}

        other ->
          failed(other)
      end
    else
      {:error, "The source needs an organization and a project"}
    end
  end

  def read(_source), do: {:error, "Koba does not know this kind of source"}

  defp level("fatal"), do: "critical"
  defp level("error"), do: "high"
  defp level("warning"), do: "medium"
  defp level(_other), do: "low"

  defp ask(_options, nil), do: {:error, "The variable with the key of this source is not set"}

  defp ask(options, token) do
    [auth: {:bearer, token}, user_agent: "koba", receive_timeout: 15_000, retry: false]
    |> Keyword.merge(options)
    |> Outside.new()
    |> Req.request()
    |> case do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      {:ok, %{status: status}} when status in [401, 403] -> {:error, :revoked}
      {:ok, %{status: status}} -> {:error, "The source answered with the status #{status}"}
      {:error, %Outside.Refused{message: message}} -> {:error, message}
      {:error, _} -> {:error, "The source does not answer"}
    end
  end

  defp failed({:error, _} = error), do: error
  defp failed(_other), do: {:error, "The source gave an answer that Koba does not know"}

  # The key is only in the environment of Koba. The row has the name of its variable.
  defp secret(%Source{secret_name: name}) when is_binary(name) and name != "" do
    case System.get_env(name) do
      value when is_binary(value) and value != "" -> value
      _ -> if(Outside.simulated?(), do: "simulated")
    end
  end

  defp secret(_source), do: if(Outside.simulated?(), do: "simulated")

  defp github_token(source) do
    secret(%{source | secret_name: source.secret_name || ""}) || Koba.GitHub.Token.read()
  rescue
    _ -> nil
  end
end
