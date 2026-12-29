defmodule Koba.Api.Pages.Inbox do
  @moduledoc """
  What a program reads of the page Inbox (#143): the items, the sources and the rules of one workspace. The
  title of an item comes from a message, so it is data. No key and no setting of a source is in the answer.
  See `Koba.Inbox.Desk`.
  """

  alias Koba.Api.Size
  alias Koba.Inbox.Desk

  # As on the page, the answer has one workspace, and nothing of another one.
  def read(fields) do
    workspaces = Desk.workspaces()
    known = Enum.map(workspaces, & &1.id)
    workspace = fields["workspace"] || hd(known)

    if workspace in known do
      items = Desk.items(workspace)
      sources = Desk.sources(workspace)

      summary = %{
        workspace: workspace,
        workspaces: workspaces,
        items: length(items),
        wait_for_the_owner: Enum.count(items, &(&1.state in ["inbox", "proposed"]))
      }

      {:ok, summary,
       [
         {"items", Size.part(items, &item/1)},
         {"sources", Size.part(sources, &source/1)},
         {"rules", Size.part(Desk.rules(workspace), &rule(&1, sources))}
       ]}
    else
      {:error, :not_found}
    end
  end

  defp item(item) do
    item
    |> Map.take(~w(id reference title owner severity deadline repository state reason count)a)
    |> Map.merge(%{
      source: item.source.name,
      kind: item.source.kind,
      first_at: item.first_at,
      last_at: item.last_at
    })
  end

  defp source(source), do: Map.take(source, ~w(id kind name state error read_at)a)

  defp rule(rule, sources) do
    source = Enum.find(sources, &(&1.id == rule.source_id))

    rule
    |> Map.take(~w(id words sender repository action)a)
    |> Map.put(:source, source && source.name)
  end
end
