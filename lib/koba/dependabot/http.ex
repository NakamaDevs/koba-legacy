defmodule Koba.Dependabot.Http do
  @moduledoc "The requests of the Dependabot task to GitHub. A request that writes has no second try."

  def graphql(query, variables) do
    case post("/graphql", %{query: query, variables: variables}) do
      {:ok, %{"errors" => [%{"message" => message} | _]}} -> {:error, message}
      {:ok, %{"data" => data}} -> {:ok, data}
      {:ok, _} -> {:error, "GitHub gave an answer that Koba does not know"}
      error -> error
    end
  end

  def post(path, body), do: request(:post, path, body)
  def patch(path, body), do: request(:patch, path, body)
  def get(path), do: request(:get, path, nil)

  defp request(method, path, body) do
    options = Application.get_env(:koba, :dependabot_req, [])

    [
      method: method,
      url: Koba.Outside.url(:github_rest) <> path,
      auth: {:bearer, Koba.GitHub.Token.read()},
      user_agent: "koba",
      receive_timeout: 30_000,
      retry: false
    ]
    |> Keyword.merge(if(body, do: [json: body], else: []))
    |> Keyword.merge(options)
    |> Koba.Outside.new()
    |> Req.request()
    |> case do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        {:ok, body}

      {:ok, %{status: status, body: %{"message" => message}}} ->
        {:error, "#{message} (HTTP #{status})"}

      {:ok, %{status: status}} ->
        {:error, "GitHub answered with status #{status}"}

      {:error, error} ->
        {:error, "No answer: " <> Exception.message(error)}
    end
  end
end
