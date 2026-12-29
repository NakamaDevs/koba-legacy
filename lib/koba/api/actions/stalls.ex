defmodule Koba.Api.Actions.Stalls do
  @moduledoc "The actions on a stale draft of a ticket. See `Koba.Work.Stalls`."

  alias Koba.Work.Stalls

  def keep(%{"item" => id}), do: answer(Stalls.keep_draft(id), id, :kept)
  def discard(%{"item" => id}), do: answer(Stalls.discard_draft(id), id, :removed)

  defp answer({:ok, item}, id, what),
    do: {:ok, %{item: id, title: item.title} |> Map.put(what, true)}

  defp answer({:error, text}, _id, _what), do: {:error, "not_done", text}
end
