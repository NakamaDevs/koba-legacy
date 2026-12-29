defmodule Koba.Upkeep.Http do
  @moduledoc """
  One request to GraphQL of GitHub for the task of a board. An error says what it means for a run:

  - `{:refused, text}`: GitHub refuses this one thing.
  - `{:stop, text}`: the sign-in, a missing right, or the limit of requests, so each request would fail.
  - `{:lost, text}`: no answer came. After a write, nobody knows if GitHub did it.
  """

  @limits ~w(RATE_LIMITED RATE_LIMIT)

  @doc "A read. After a short error, it tries again."
  def read(query, variables), do: post(query, variables, :transient)

  @doc "A change. It never tries again, because the first try can have done it."
  def write(query, variables), do: post(query, variables, false)

  defp post(query, variables, retry) do
    options = Application.get_env(:koba, :tracker_options)

    if options == nil and Application.get_env(:koba, :upkeep_closed, false) do
      {:stop, "A test must not ask the real GitHub"}
    else
      with {:ok, token} <- token() do
        [
          url: Koba.Outside.url(:github_graphql),
          auth: {:bearer, token},
          user_agent: "koba",
          receive_timeout: 30_000,
          retry: retry
        ]
        |> Keyword.merge(options || [])
        |> Koba.Outside.new()
        |> Req.post(json: %{query: query, variables: variables})
        |> answer()
      end
    end
  end

  defp token do
    case Koba.GitHub.Token.read() do
      "" <> token when token != "" -> {:ok, token}
      _ -> {:stop, "Koba has no sign-in for GitHub"}
    end
  rescue
    _ -> {:stop, "Koba has no sign-in for GitHub. Use gh auth login"}
  end

  # GraphQL has the status 200 also for an error.
  defp answer({:ok, %{status: 200, body: %{"errors" => [_ | _] = errors}}}), do: error(errors)
  defp answer({:ok, %{status: 200, body: %{"data" => %{} = data}}}), do: {:ok, data}

  defp answer({:ok, %{status: status, body: body}}) do
    text = if is_map(body) and is_binary(body["message"]), do: "#{body["message"]} ", else: ""

    cond do
      status == 401 -> {:stop, "GitHub refuses the sign-in of Koba (HTTP 401)"}
      status in [403, 429] -> {:stop, "GitHub refuses more requests: #{text}(HTTP #{status})"}
      status in 400..499 -> {:refused, "#{text}(HTTP #{status})"}
      true -> {:lost, "GitHub gave no good answer (HTTP #{status})"}
    end
  end

  defp answer({:error, error}),
    do: {:lost, "GitHub did not answer: #{Exception.message(error)}"}

  defp error(errors) do
    types = Enum.map(errors, & &1["type"])
    text = errors |> Enum.map_join(" ", &to_string(&1["message"])) |> String.slice(0, 500)

    cond do
      "INSUFFICIENT_SCOPES" in types -> {:stop, right(text)}
      "FORBIDDEN" in types -> {:stop, "The sign-in of Koba misses a right on GitHub: #{text}"}
      Enum.any?(types, &(&1 in @limits)) or text =~ ~r/rate limit/i -> {:stop, text}
      text =~ "Something went wrong" -> {:lost, "GitHub had an error: #{text}"}
      true -> {:refused, text}
    end
  end

  # The message is long, and it names the rights in the form ['read:project'].
  defp right(text) do
    names =
      for [list] <- Regex.scan(~r/scopes: \[([^\]]*)\]/, text, capture: :all_but_first),
          [name] <- Regex.scan(~r/'([^']+)'/, list, capture: :all_but_first),
          uniq: true,
          do: name

    if names == [],
      do: "The sign-in of Koba misses a right on GitHub: #{text}",
      else: "The sign-in of Koba misses this right on GitHub: #{Enum.join(names, " or ")}"
  end
end
