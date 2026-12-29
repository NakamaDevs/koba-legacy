defmodule Koba.Api.Actions.Memory do
  @moduledoc "The actions of the page Memory. See `Koba.Memory`."

  alias Koba.Memory

  # A program cannot add a fact as the owner. A step gives its facts in its handoff.
  def correct(fields), do: answer(Memory.correct(fields["fact"], fields["text"], "api"))
  def delete(fields), do: answer(Memory.delete(fields["fact"]))

  defp answer({:ok, fact}),
    do: {:ok, %{fact: Map.take(fact, ~w(id repository text source state updated_at)a)}}

  defp answer({:error, text}), do: {:error, "not_done", text}
end
