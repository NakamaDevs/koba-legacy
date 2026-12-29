defmodule Koba.Api.Actions.Triage do
  @moduledoc "The actions of the page Triage. See `docs/specs/k84-act-through-mcp.md`."

  alias Koba.Api.Answer
  alias Koba.Triage

  @doc "Makes the ticket of an event in the backlog of its repository. It starts no correction."
  def ticket(%{"event" => id}) do
    case Triage.ticket(id) do
      {:ok, item} -> {:ok, %{event: id, state: item.state, number: item.number, url: item.url}}
      {:error, text} -> {:error, "not_done", Answer.clean(text)}
    end
  end

  def ignore(%{"event" => id}) do
    case Triage.ignore(id) do
      {:ok, event} -> {:ok, %{event: id, state: event.state}}
      {:error, text} -> {:error, "not_found", text}
    end
  end
end
