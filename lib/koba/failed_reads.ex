defmodule Koba.FailedReads do
  @moduledoc """
  Says in plain words which repositories failed in a read, and why. The log has the complete reason.
  See `docs/specs/k53-say-why-a-read-failed.md`.
  """

  @names 10
  @length 300

  @doc "The text for the results of a read, or nil when each one is good."
  def text(results) do
    failed = for {name, result} <- results, result != :ok, do: {name, reason(result)}
    shown = Enum.take(failed, @names)
    more = length(failed) - length(shown)

    # The first name of each reason gives the order.
    groups =
      for reason <- shown |> Enum.map(&elem(&1, 1)) |> Enum.uniq() do
        names = for {name, ^reason} <- shown, do: name
        "#{Enum.join(names, ", ")}: #{String.trim_trailing(reason, ".")}."
      end

    if failed != [] do
      ["#{length(failed)} of #{length(results)} repositories failed." | groups]
      |> Enum.concat(if(more > 0, do: ["And #{more} more."], else: []))
      |> Enum.join(" ")
    end
  end

  @doc "The reason of one error, for a person."
  def reason({:error, reason}), do: reason |> words() |> String.slice(0, @length)

  defp words(text) when is_binary(text), do: text
  defp words(:no_linear_key), do: "there is no key for Linear"
  defp words({:http, 401}), do: "the key or the token is not valid (HTTP 401)"
  defp words({:http, 403}), do: "the access was refused (HTTP 403)"
  defp words({:http, status}) when status >= 500, do: "no answer (HTTP #{status})"
  defp words({:http, status}), do: "HTTP #{status}"
  defp words({:request, text}), do: "no connection: #{text}"

  defp words({:save, number, reason}),
    do: "ticket #{number} was not saved and shows old data, because #{why(reason)}"

  defp words({:saves, failed}) do
    shown = for {number, reason} <- Enum.take(failed, 5), do: "#{number} (#{why(reason)})"
    more = length(failed) - length(shown)
    rest = if more > 0, do: ", and #{more} more", else: ""
    "#{length(failed)} tickets were not saved and show old data: #{Enum.join(shown, ", ")}#{rest}"
  end

  defp words({:graphql, messages}) do
    text = messages |> Enum.uniq() |> Enum.join(" ")

    cond do
      text =~ "Could not resolve to a Repository" ->
        "the repository was not found, or the token cannot see it"

      text =~ "not accessible" ->
        "the access was refused: #{text}"

      true ->
        "an error in the answer: #{text}"
    end
  end

  defp words(other), do: inspect(other)

  # Why the agent of a ticket did not save. An error can have the text of a ticket, so only fixed words go on.
  defp why(reason) do
    cond do
      Koba.Tickets.Store.faulted?(reason) ->
        "the database refused a write in the middle of a turn and Koba could not repair the agent"

      match?({:timeout, _}, reason) or reason in [:timeout, :activation_timeout] ->
        "the agent did not answer in time"

      match?({:exit, _}, reason) ->
        "the agent stopped"

      match?({:not_committed, _}, reason) ->
        "the turn was not saved"

      true ->
        "the save failed"
    end
  end
end
