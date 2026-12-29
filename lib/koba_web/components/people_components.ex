defmodule KobaWeb.PeopleComponents do
  @moduledoc "The parts of the page People, and its short block on Home. See `Koba.People`."
  use KobaWeb, :html

  alias Koba.People

  attr :item, :map, required: true

  @doc "One item of a person: what it is, its link, and why it needs a look."
  def person_item(assigns) do
    ~H"""
    <li class="flex flex-wrap items-baseline gap-x-2 gap-y-1 py-1.5" data-item={@item.key}>
      <span class="text-xs text-muted-foreground">{People.words(@item.kind)}</span>
      <a href={@item.url} class="font-medium underline-offset-4 hover:underline">
        {@item.repository} {People.reference(@item)}
      </a>
      <span class="min-w-0 break-words">{@item.title}</span>
      <span :if={@item.status} class="text-xs text-muted-foreground">{@item.status}</span>
      <.badge :for={flag <- @item.flags} variant={if(flag == :new, do: "default", else: "outline")}>
        {People.flag(flag)}
      </.badge>
    </li>
    """
  end

  attr :problems, :list, required: true

  @doc "Says which reads failed, so that an empty list does not look like \"nothing\"."
  def people_problems(assigns) do
    ~H"""
    <.alert :if={@problems != []} id="people-problems" role="status">
      <.lucide name="lucide-triangle-exclamation-point" class="text-amber-700 dark:text-amber-400" />
      <.alert_title>Koba could not read everything</.alert_title>
      <.alert_description>
        <p :for={problem <- Enum.take(@problems, 8)}>{problem}</p>
        <p :if={length(@problems) > 8}>And {length(@problems) - 8} more.</p>
      </.alert_description>
    </.alert>
    """
  end

  attr :ticket, :map, required: true

  @doc """
  For the page of a ticket: who else is an assignee before the start, and what Koba wrote or waits to write to
  the tracker. See `Koba.TrackerWrites`.
  """
  def tracker_lines(assigns) do
    assigns =
      assign(assigns,
        on?: Koba.TrackerWrites.on?(assigns.ticket.repository),
        others: Koba.TrackerWrites.others(assigns.ticket),
        lines: Koba.TrackerWrites.lines(assigns.ticket.repository, assigns.ticket.number)
      )

    ~H"""
    <div id="tracker-writes" class="space-y-0.5 text-sm text-muted-foreground">
      <p :if={@on? and @others != []} id="other-assignees">
        Assigned now: {Enum.join(@others, ", ")}. At the start, Koba adds you and removes nobody.
      </p>
      <p :if={!@on?}>
        <code>tracker_writes</code>
        is off for this repository, so Koba writes no assignee and no status.
      </p>
      <p :for={line <- @lines} data-tracker-write={line.action}>
        {line.text}
        <span :if={line.state in ~w(pending claimed)}>
          It waits in the <.link navigate={~p"/outbox"} class="underline">outbox</.link>.
        </span>
        <span :if={line.state in ~w(blocked conflict)} class="text-amber-700 dark:text-amber-400">
          It is blocked: {line.reason}
        </span>
      </p>
    </div>
    """
  end

  attr :people, :map, required: true, doc: "from `Koba.People.home/0`"

  @doc "For Home: only what is new or waits too long for the owner."
  def people_home(assigns) do
    ~H"""
    <section :if={@people.items != [] or @people.problems == []} id="people-home" class="space-y-1">
      <div class="flex items-baseline justify-between gap-2">
        <h2 class="text-sm font-semibold">Assigned to you</h2>
        <.link
          navigate={~p"/people"}
          class="text-sm text-muted-foreground underline-offset-4 hover:underline"
        >
          {plural(@people.assigned, "item")} on the page People
        </.link>
      </div>
      <ul :if={@people.items != []} class="divide-y text-sm">
        <.person_item :for={item <- Enum.take(@people.items, 8)} item={item} />
      </ul>
      <p :if={length(@people.items) > 8} class="text-sm text-muted-foreground">
        And {length(@people.items) - 8} more.
      </p>
      <p :if={@people.items == []} class="text-sm text-muted-foreground">
        Nothing is new for you, and nothing waits too long.
      </p>
    </section>
    """
  end
end
