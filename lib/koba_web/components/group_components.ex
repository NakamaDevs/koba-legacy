defmodule KobaWeb.GroupComponents do
  @moduledoc "The picker of a group of repositories. A group sets the filter `repos` of a page. See `Koba.Groups`."
  use Phoenix.Component

  alias Koba.Groups

  @doc "The groups as links to `page`. The group of the present filter is marked."
  attr :id, :string, default: "group-picker"
  attr :page, :string, required: true, doc: "the address of the page, without a query"
  attr :selected, :list, default: [], doc: "the repositories of the filter now"

  def picker(assigns) do
    assigns = assign(assigns, groups: Groups.all(), now: Groups.of(assigns.selected))

    ~H"""
    <nav
      :if={@groups != []}
      id={@id}
      aria-label="Groups of repositories"
      class="flex flex-wrap items-center gap-2 text-sm"
    >
      <span class="text-muted-foreground">Groups:</span>
      <.link
        :for={group <- @groups}
        patch={@page <> "?" <> URI.encode_query(repos: Groups.filter(group))}
        aria-current={@now && @now.id == group.id && "true"}
        title={Enum.join(group.repositories, ", ")}
        class={[
          "inline-flex min-h-9 items-center rounded-full border px-3 font-medium transition-colors",
          if(@now && @now.id == group.id, do: "bg-foreground text-background", else: "hover:bg-muted")
        ]}
      >
        {group.name}
      </.link>
      <.link
        navigate="/settings#settings-groups"
        class="inline-flex min-h-9 items-center underline underline-offset-4"
      >
        Change the groups
      </.link>
    </nav>
    """
  end
end
