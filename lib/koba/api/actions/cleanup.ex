defmodule Koba.Api.Actions.Cleanup do
  @moduledoc """
  The action that removes what a ticket left on this computer (#5). It does what the button of the page
  Tickets does. See `Koba.Cleanup.Remover`.

  Without `confirm`, it removes nothing, and its answer names each item that can go, with the ignored files.
  With `confirm` and the names in `items`, it removes these items after a new check of each one.
  """

  alias Koba.Cleanup.Remover

  def remove(%{"repository" => repository} = fields) do
    mode = if fields["build"] == true, do: :build, else: :all
    names = fields |> Map.get("items", "") |> to_string() |> String.split(",", trim: true)
    names = Enum.map(names, &String.trim/1)

    case Remover.preview(repository, fields["number"]) do
      {:error, text} ->
        {:error, "not_done", text}

      {:ok, plan} ->
        possible = for entry <- plan.entries, Remover.can?(entry, mode), do: entry.name

        cond do
          possible == [] ->
            {:error, "not_done", "Nothing of this ticket can go now. " <> reasons(plan)}

          fields["confirm"] != true or names == [] ->
            {:error, "needs_confirm",
             "This removes from this computer:\n#{Remover.text(plan, mode)}\n" <>
               "Ask the person, and then use confirm with the names in items, with commas between them."}

          names -- possible != [] ->
            {:error, "not_done",
             "These names cannot go now: #{Enum.join(names -- possible, ", ")}. " <> reasons(plan)}

          true ->
            with {:ok, report} <- Remover.remove(plan, names, mode),
                 do: {:ok, report(report)},
                 else: ({:error, text} -> {:error, "not_done", text})
        end
    end
  end

  defp reasons(plan) do
    plan.entries
    |> Enum.filter(&(&1.reasons != []))
    |> Enum.map_join(" ", &"#{&1.name}: #{Enum.join(&1.reasons, ", ")}.")
  end

  defp report(report) do
    %{
      repository: report.repository,
      number: report.number,
      mode: report.mode,
      freed_kb: report.freed_kb,
      items: for(line <- report.lines, do: Map.take(line, [:name, :done, :kept, :branch, :tip]))
    }
  end
end
