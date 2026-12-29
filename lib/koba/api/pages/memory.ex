defmodule Koba.Api.Pages.Memory do
  @moduledoc "The page Memory for MCP, the API, and `koba page`. See `Koba.Memory`."

  alias Koba.Api.Size
  alias Koba.Memory

  def memory(fields) do
    only = fields["repository"]
    facts = Memory.list(only)
    deleted = Memory.deleted(only)

    {:ok, %{facts: length(facts), deleted: length(deleted)},
     [
       {"facts", Size.part(facts, &fact/1)},
       {"deleted", Size.part(deleted, &fact/1)},
       {"repositories",
        Size.part(Memory.repositories(), fn {name, count} -> %{repository: name, facts: count} end)}
     ]}
  end

  defp fact(fact) do
    Map.take(
      fact,
      ~w(id repository text source trusted number step parts state inserted_at updated_at)a
    )
  end
end
