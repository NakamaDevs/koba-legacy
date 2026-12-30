defmodule KobaWeb.PagesRuleTest do
  @moduledoc """
  What a page of Koba shows, MCP can read. See `docs/specs/k52-read-everything-through-mcp.md`.

  A new page needs an entry in `Koba.Api.Pages`. A new card, or a new component with data, needs a line in
  `shows` of this entry, with the part that has the same data.
  """
  use ExUnit.Case, async: true

  alias Koba.Api.Pages

  # They only open another page.
  @passages ~w(/notifications/:id /notifications/:id/rex)

  # The pages of the accounts (#57): the passkeys, the invites, the sessions, and the guests. The API and MCP
  # read no data of an account, so these pages have no entry.
  @accounts ~w(/accounts /account /guest)

  # These components have no data of their own, or they are a part of the row of a card.
  @small ~w(button card_content card_description card_header card_title progress lucide link table table_body
            table_cell table_head table_header table_row badge alert alert_title alert_description
            task_state state_badge step wait_label pulls local_work plan_line repository_name work_button work_state
            no_work_here breadcrumb breadcrumb_item breadcrumb_list breadcrumb_page breadcrumb_separator
            form input textarea checkbox dialog dialog_content dialog_description dialog_footer dialog_header
            dialog_title alert_dialog alert_dialog_action alert_dialog_cancel alert_dialog_content
            alert_dialog_description alert_dialog_footer alert_dialog_header alert_dialog_title
            alert_dialog_trigger)

  defp views do
    for %{
          plug: Phoenix.LiveView.Plug,
          path: path,
          metadata: %{phoenix_live_view: {view, _, _, _}}
        } <-
          KobaWeb.Router.__routes__(),
        not String.starts_with?(path, "/dev"),
        # K45: the pages of the package Jido Studio. The code and the data of its cards are not from Koba.
        path != "/studio" and not String.starts_with?(path, "/studio/"),
        path not in @passages,
        path not in @accounts,
        do: {path, view}
  end

  defp code(view), do: File.read!(view.module_info(:compile)[:source])

  # The IDs of the cards, and the components that are not in this file and that are not small.
  defp shown(code) do
    cards =
      for [tag] <- Regex.scan(~r/<\.card(?=[\s>])(?:[^>{]|\{[^}]*\})*>/, code) do
        # `id="tasks"`, `id={"task-" <> id}`, `id={"task-#{id}"}`, and `id={@id}`.
        case Regex.run(~r/\sid=(?:"([^"]+)"|\{"([^"#]+)|\{(@\w+)\})/, tag) do
          [_, id] -> id
          [_, "", start] -> start <> "*"
          [_, "", "", assign] -> assign
          nil -> "a card without an ID: " <> tag
        end
      end

    own = for [_, name] <- Regex.scan(~r/defp (\w+)\(assigns\)/, code), do: name

    other =
      for [_, name] <- Regex.scan(~r/<\.(\w+)/, code),
          name not in ["card" | own ++ @small],
          do: "." <> name

    Enum.uniq(cards ++ other)
  end

  test "K52-AC1 each page has an entry" do
    known = Pages.all() |> Enum.map(& &1.address) |> Enum.uniq()
    paths = views() |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    assert paths -- known == []
    assert known -- paths == []
  end

  test "K52-AC1 each card of a page has a part with the same data" do
    for {path, view} <- views() do
      entries = Enum.filter(Pages.all(), &(&1.address == path))
      shows = for entry <- entries, {name, part} <- entry.shows, do: {name, part, entry}
      without = Enum.flat_map(entries, &Map.keys(&1[:without] || %{}))
      names = Enum.map(shows, &elem(&1, 0)) ++ without

      assert Enum.sort(shown(code(view))) == Enum.sort(names),
             "#{inspect(view)} and the entries of #{path} in Koba.Api.Pages are not the same"

      for {name, part, entry} <- shows,
          do: assert(part in ["summary" | entry.parts], "#{path} #{name}: no part #{part}")
    end
  end

  test "K52-AC1 the test sees a new card and a new component" do
    code = ~s(<.card id="new"><.new_list /></.card><.card :if={@a > 1} class="x"></.card>)
    assert ["new", "a card without an ID: " <> _, ".new_list"] = shown(code)

    assert shown(~S(<.card id={"one-" <> @a}><.card id={"two-#{@b}"}><.card id={@id}>)) ==
             ["one-*", "two-*", "@id"]
  end
end
