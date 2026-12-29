defmodule Koba.Triage.GitHub do
  @moduledoc """
  The requests of the triage to GitHub. All of them read, except `comment/3`, which adds one comment to an
  issue that already has the problem.
  """

  alias Koba.GitHub.Token

  @doc "Reads JSON from the REST API: `{:ok, body}` or `{:error, text}`."
  def get(path, query) do
    case Req.get(request(), url: path, params: query) do
      {:ok, %{status: 200, body: %{} = body}} -> {:ok, body}
      {:ok, %{status: 200, body: body}} when is_list(body) -> {:ok, body}
      other -> failed(other)
    end
  end

  @doc "Reads a text, for example the log of a job. GitHub sends the reader to another address."
  def text(path) do
    case Req.get(request(), url: path, decode_body: false, redirect: true, max_redirects: 3) do
      {:ok, %{status: 200, body: body}} when is_binary(body) ->
        {:ok, String.replace_invalid(body)}

      other ->
        failed(other)
    end
  end

  @doc "The open and closed issues of a repository with these words, without pull requests."
  def search(repository, words) do
    query = "repo:#{repository} is:issue #{Enum.join(words, " ")}"

    case get("/search/issues", q: query, per_page: 8) do
      {:ok, %{"items" => items}} ->
        {:ok,
         for item <- items do
           %{
             number: to_string(item["number"]),
             title: item["title"],
             state: item["state"],
             url: item["html_url"],
             author: get_in(item, ["user", "login"]),
             author_kind: Koba.Trusted.github_kind(item["user"])
           }
         end}

      {:ok, _} ->
        {:ok, []}

      error ->
        error
    end
  end

  @doc "The commits of a branch since a time, the newest first, as short lines."
  def commits(repository, since) do
    case get("/repos/#{repository}/commits", since: since, per_page: 20) do
      {:ok, commits} when is_list(commits) ->
        {:ok,
         for commit <- commits do
           title = commit["commit"]["message"] |> to_string() |> String.split("\n") |> hd()
           "#{String.slice(commit["sha"], 0, 8)} #{String.slice(title, 0, 120)}"
         end}

      {:ok, _} ->
        {:ok, []}

      error ->
        error
    end
  end

  @doc "Adds one comment to an issue. A request that writes has no second try."
  def comment(repository, number, body) do
    case Req.post(request(),
           url: "/repos/#{repository}/issues/#{number}/comments",
           json: %{body: body}
         ) do
      {:ok, %{status: 201, body: %{"html_url" => url}}} -> {:ok, url}
      other -> failed(other)
    end
  end

  defp request do
    options = Application.get_env(:koba, :triage_options, [])

    # Without a token, GitHub still answers for a public repository.
    auth = if token = token(), do: [auth: {:bearer, token}], else: []

    [
      base_url: Koba.Outside.url(:github_rest),
      user_agent: "koba",
      headers: [accept: "application/vnd.github+json"],
      receive_timeout: 20_000,
      retry: false
    ]
    |> Keyword.merge(auth)
    |> Koba.Outside.new()
    |> Req.merge(options)
  end

  defp token do
    Token.read()
  rescue
    _ -> nil
  end

  defp failed({:ok, %{status: status}}) when status in [401, 403],
    do: {:error, "GitHub refused the request (HTTP #{status})"}

  defp failed({:ok, %{status: 404}}),
    do: {:error, "GitHub does not have this, or Koba cannot see it"}

  defp failed({:ok, %{status: status}}), do: {:error, "GitHub answered with status #{status}"}
  defp failed({:error, error}), do: {:error, "No answer: " <> Exception.message(error)}
end
