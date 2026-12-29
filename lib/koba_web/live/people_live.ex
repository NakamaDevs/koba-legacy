defmodule KobaWeb.PeopleLive do
  @moduledoc "What is assigned to each person, what is new, and what waits too long. See `Koba.People`."
  use KobaWeb, :live_view

  import KobaWeb.PeopleComponents

  alias Koba.People

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Koba.Observer.subscribe()
    report = People.report()
    # The page keeps what was new at this look. The next look has it as seen.
    if connected?(socket), do: People.look(report)

    {:ok, assign(socket, page_title: "People", report: report, checks: People.checks())}
  end

  # A new read keeps the marks of this look, so that an item does not lose "New" while the owner reads.
  @impl true
  def handle_info(:observed, socket) do
    new =
      for group <- socket.assigns.report.people,
          item <- group.items,
          :new in item.flags,
          do: item.key

    report = People.report()

    people =
      for group <- report.people do
        items =
          for item <- group.items do
            if item.key in new and :new not in item.flags,
              do: %{item | flags: [:new | item.flags]},
              else: item
          end

        %{group | items: items}
      end

    People.look(report)
    {:noreply, assign(socket, report: %{report | people: people})}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">People</h1>
        <p class="text-sm text-muted-foreground">
          What is assigned to each person of <code>koba.json</code>
          in GitHub and Linear. Koba only reads here, and it assigns nobody.
        </p>
      </div>

      <.people_problems problems={@report.problems} />

      <.card :for={group <- @report.people} id={"person-#{slug(group.name)}"}>
        <.card_content class="space-y-2 p-6">
          <div class="flex flex-wrap items-baseline justify-between gap-2">
            <h2 class="text-lg font-semibold">
              {group.name}
              <span :if={group.owner?} class="text-sm font-normal text-muted-foreground">owner</span>
            </h2>
            <p class="text-sm text-muted-foreground">
              {plural(length(group.items), "item")}, {group.new} new, {group.late} too long, {plural(
                group.in_work,
                "ticket"
              )} in work
            </p>
          </div>
          <p :if={group.busy?} class="text-sm text-amber-700 dark:text-amber-400">
            This person has more than 5 open tickets in work.
          </p>
          <ul :if={group.items != []} class="divide-y text-sm">
            <.person_item :for={item <- group.items} item={item} />
          </ul>
          <p :if={group.items == [] and People.nothing(@report, group.owner?)} class="text-sm">
            {People.nothing(@report, group.owner?)}
          </p>
          <p
            :if={group.items == [] and !People.nothing(@report, group.owner?)}
            class="text-sm text-muted-foreground"
          >
            Koba found no item, but it could not read everything. So this is not "nothing".
          </p>
        </.card_content>
      </.card>

      <.card :if={"unassigned" in @report.checks} id="people-unassigned">
        <.card_content class="space-y-2 p-6">
          <h2 class="text-lg font-semibold">In work, but without an assignee</h2>
          <ul :if={@report.unassigned != []} class="divide-y text-sm">
            <.person_item :for={item <- @report.unassigned} item={item} />
          </ul>
          <p :if={@report.unassigned == []} class="text-sm text-muted-foreground">
            Each ticket in work has an assignee.
          </p>
        </.card_content>
      </.card>

      <.card id="people-checks">
        <.card_content class="space-y-2 p-6">
          <h2 class="text-lg font-semibold">The checks</h2>
          <ul class="text-sm">
            <li
              :for={{name, text} <- @checks}
              class="flex items-baseline gap-2 py-1"
              data-check={name}
            >
              <.badge variant={if(name in @report.checks, do: "default", else: "outline")}>
                {if(name in @report.checks, do: "On", else: "Off")}
              </.badge>
              <span>{text}</span>
            </li>
          </ul>
          <p class="text-sm text-muted-foreground">
            Turn a check off with <code>people_checks</code>
            in <code>koba.json</code>, for example <code>{~s({"busy": false})}</code>. The list
            <code>people</code>
            has a name, the name in GitHub, and the name in Linear of each person. The first one is the owner.
          </p>
          <p class="text-sm text-muted-foreground">
            Last read: {local_time(@report.checked_at)}, {plural(
              @report.repositories,
              "repository",
              "repositories"
            )}.
          </p>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
