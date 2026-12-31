defmodule KobaWeb.SettingsLive do
  @moduledoc """
  One page for the settings: the computers with their Rex servers and projects, the groups of repositories, the
  limits and the models of the agents, the place of the schedule, the history, the invites, the sessions, and
  "Sign out". See issues 111 and 9. The page shows no key.
  """
  use KobaWeb, :live_view

  alias Koba.{Computers, Groups, History, Work, Workspace}
  alias Koba.Computers.Connections
  alias Koba.History.Lease

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Computers.subscribe()
      Groups.subscribe()
    end

    {:ok,
     socket
     |> assign(page_title: "Settings", editing: nil)
     |> assign(group_form: to_form(%{"name" => "", "repositories" => []}, as: :group))
     |> load()}
  end

  defp load(socket) do
    report = Workspace.report()
    lease = Lease.setting()

    assign(socket,
      computers: Computers.list(),
      connected: Connections.list(),
      projects: length(report.config["repositories"]),
      names:
        report.repositories
        |> Enum.map(& &1.repository)
        |> Enum.filter(& &1)
        |> Enum.uniq()
        |> Enum.sort_by(&String.downcase/1),
      groups: Groups.all(),
      setting: Work.setting(),
      schedule: Lease.state(),
      lease_form:
        to_form(%{"place" => lease.place, "server" => lease.server || ""}, as: :schedule),
      history: History.counts()
    )
  end

  @impl true
  def handle_info(_event, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("edit", %{"id" => id}, socket),
    do: {:noreply, assign(socket, editing: String.to_integer(id))}

  def handle_event("cancel", _params, socket), do: {:noreply, assign(socket, editing: nil)}

  # Each event below changes a setting. On a server, only the owner is signed in.
  def handle_event(_event, _params, %{assigns: %{work: %{computers?: false}}} = socket),
    do: {:noreply, put_flash(socket, :error, "This page only reads here.")}

  def handle_event("group-create", %{"group" => fields}, socket) do
    case Groups.create(fields["name"], fields["repositories"]) do
      :ok ->
        {:noreply,
         socket
         |> assign(group_form: to_form(%{"name" => "", "repositories" => []}, as: :group))
         |> load()}

      {:error, message} ->
        {:noreply,
         socket |> assign(group_form: to_form(fields, as: :group)) |> put_flash(:error, message)}
    end
  end

  def handle_event("group-change", %{"group" => %{"id" => id} = fields}, socket) do
    case Groups.change(String.to_integer(id), fields["name"], fields["repositories"]) do
      :ok -> {:noreply, socket |> assign(editing: nil) |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("group-delete", %{"id" => id}, socket) do
    Groups.delete(String.to_integer(id))
    {:noreply, socket |> assign(editing: nil) |> load()}
  end

  def handle_event("schedule", %{"schedule" => fields}, socket) do
    case Lease.save(fields["place"], fields["server"]) do
      :ok ->
        {:noreply, socket |> put_flash(:info, "Koba saved the place of the schedule.") |> load()}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp repos(group), do: [repos: Groups.filter(group)]

  attr :form_id, :string, required: true
  attr :names, :list, required: true
  attr :selected, :list, required: true

  defp repository_boxes(assigns) do
    ~H"""
    <fieldset class="space-y-1">
      <legend class="font-medium">Repositories</legend>
      <input type="hidden" name="group[repositories][]" value="" />
      <div class="grid max-h-56 gap-x-4 overflow-y-auto sm:grid-cols-2">
        <label
          :for={name <- Enum.uniq(@names ++ @selected)}
          class="flex min-h-9 items-center gap-2 break-all"
        >
          <input
            type="checkbox"
            id={@form_id <> "-" <> slug(name)}
            name="group[repositories][]"
            value={name}
            checked={name in @selected}
            class="size-4 shrink-0"
          />
          {name}
        </label>
      </div>
    </fieldset>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Settings</h1>
        <p class="text-sm text-muted-foreground">
          The settings of Koba in one place. A change stays after a restart. This page shows no key.
        </p>
      </div>

      <.card id="settings-computers">
        <.card_header>
          <.card_title class="text-lg">Computers</.card_title>
          <.card_description>
            Each computer with its connection, its Rex server, and its clones.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-3 text-sm">
          <p :if={@computers == []} class="text-muted-foreground">
            {if @work.server?,
              do: "No computer is added yet.",
              else: "Only this computer. Other computers connect to a Koba on a server."}
          </p>
          <article
            :for={computer <- @computers}
            id={"settings-computer-" <> computer.id}
            class="space-y-1 border-b pb-3 last:border-0"
          >
            <.link
              navigate={~p"/computers/#{computer.id}"}
              class="font-medium underline underline-offset-4"
            >{computer.name}</.link>
            <.computer_connection connected?={computer.id in @connected} computer={computer} />
            <p :if={computer.state}>{plural(length(computer.state.clones), "clone")}</p>
            <.computer_rex :if={computer.state} state={computer.state} />
            <p :if={!computer.state} class="text-muted-foreground">Koba has no state of it yet.</p>
          </article>
          <.link
            navigate={~p"/computers"}
            class="inline-flex min-h-9 items-center font-medium underline underline-offset-4"
          >
            Add or remove a computer
          </.link>
        </.card_content>
      </.card>

      <.card id="settings-projects">
        <.card_header>
          <.card_title class="text-lg">Projects</.card_title>
          <.card_description>
            {plural(@projects, "project")} in <code>{Workspace.config_name()}</code>.
          </.card_description>
        </.card_header>
        <.card_content class="flex flex-wrap gap-x-6 gap-y-1 text-sm">
          <.link
            navigate={~p"/projects"}
            class="inline-flex min-h-9 items-center font-medium underline underline-offset-4"
          >What each project has</.link>
          <.link
            navigate={~p"/repositories"}
            class="inline-flex min-h-9 items-center font-medium underline underline-offset-4"
          >Repositories</.link>
          <.link
            navigate={~p"/dependencies"}
            class="inline-flex min-h-9 items-center font-medium underline underline-offset-4"
          >Dependencies</.link>
          <.link
            navigate={~p"/security"}
            class="inline-flex min-h-9 items-center font-medium underline underline-offset-4"
          >Security</.link>
          <.link
            navigate={~p"/notifications"}
            class="inline-flex min-h-9 items-center font-medium underline underline-offset-4"
          >Notifications</.link>
        </.card_content>
      </.card>

      <.card id="settings-groups">
        <.card_header>
          <.card_title class="text-lg">Groups of repositories</.card_title>
          <.card_description>
            A name for a list of repositories. A group opens a page with a filter for them.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4 text-sm">
          <p :if={@groups == []} class="text-muted-foreground">There is no group yet.</p>
          <article :for={group <- @groups} id={"group-#{group.id}"} class="space-y-2 border-b pb-3">
            <div :if={@editing != group.id}>
              <p class="font-medium">{group.name}</p>
              <p class="break-words text-muted-foreground">{Enum.join(group.repositories, ", ")}</p>
              <p class="flex flex-wrap gap-x-4">
                <.link
                  navigate={~p"/?#{[repo: Groups.filter(group)]}"}
                  class="inline-flex min-h-9 items-center underline underline-offset-4"
                >Work</.link>
                <.link
                  navigate={~p"/tickets?#{repos(group)}"}
                  class="inline-flex min-h-9 items-center underline underline-offset-4"
                >Tickets</.link>
                <.link
                  navigate={~p"/plan?#{repos(group)}"}
                  class="inline-flex min-h-9 items-center underline underline-offset-4"
                >Plan</.link>
                <.link
                  navigate={~p"/dependencies?#{repos(group)}"}
                  class="inline-flex min-h-9 items-center underline underline-offset-4"
                >Dependencies</.link>
              </p>
              <div :if={@work.computers?} class="flex flex-wrap gap-2">
                <.button
                  id={"group-edit-#{group.id}"}
                  size="sm"
                  variant="outline"
                  phx-click="edit"
                  phx-value-id={group.id}
                >Change</.button>
                <.button
                  id={"group-delete-#{group.id}"}
                  size="sm"
                  variant="outline"
                  phx-click="group-delete"
                  phx-value-id={group.id}
                  data-confirm={"Delete the group #{group.name}? The repositories stay."}
                >
                  Delete
                </.button>
              </div>
            </div>
            <.form
              :if={@editing == group.id}
              for={to_form(%{}, as: :group)}
              id={"group-form-#{group.id}"}
              phx-submit="group-change"
              class="space-y-3"
            >
              <input type="hidden" name="group[id]" value={group.id} />
              <label class="block space-y-1">
                <span class="font-medium">Name</span>
                <.input
                  type="text"
                  id={"group-name-#{group.id}"}
                  name="group[name]"
                  value={group.name}
                  maxlength="60"
                  autocomplete="off"
                />
              </label>
              <.repository_boxes
                form_id={"group-#{group.id}"}
                names={@names}
                selected={group.repositories}
              />
              <div class="flex gap-2">
                <.button type="submit" size="sm">Save</.button>
                <.button type="button" size="sm" variant="outline" phx-click="cancel">Cancel</.button>
              </div>
            </.form>
          </article>

          <.form
            :if={@work.computers?}
            for={@group_form}
            id="group-new"
            phx-submit="group-create"
            class="space-y-3"
          >
            <p class="font-medium">A new group</p>
            <label class="block space-y-1">
              <span class="font-medium">Name</span>
              <.input
                id="group-new-name"
                field={@group_form[:name]}
                maxlength="60"
                autocomplete="off"
              />
            </label>
            <.repository_boxes
              form_id="group-new"
              names={@names}
              selected={List.wrap(@group_form[:repositories].value)}
            />
            <.button type="submit" id="group-save" size="sm" variant="outline">Save the group</.button>
          </.form>
        </.card_content>
      </.card>

      <.card id="settings-agents">
        <.card_header>
          <.card_title class="text-lg">Limits and models of the agents</.card_title>
        </.card_header>
        <.card_content class="space-y-2 text-sm">
          <dl class="grid gap-x-4 gap-y-1 sm:grid-cols-[14rem_1fr]">
            <dt class="text-muted-foreground">Where an agent runs</dt>
            <dd>{@setting.place}</dd>
            <dt class="text-muted-foreground">Heavy steps at one time</dt>
            <dd>{@setting.heavy_steps || "The default of Koba"}</dd>
            <dt class="text-muted-foreground">Limit of the load</dt>
            <dd>{@setting.load_limit || "The default of Koba"}</dd>
            <dt class="text-muted-foreground">Cost of one day, at API prices</dt>
            <dd>
              {if @setting.day_cost, do: "$#{@setting.day_cost} at API prices", else: "No limit"}
            </dd>
            <dt class="text-muted-foreground">Queue</dt>
            <dd>{@setting.queue}</dd>
            <dt class="text-muted-foreground">Steps with a model of their own</dt>
            <dd>{map_size(@setting.models || %{})}</dd>
          </dl>
          <p class="flex flex-wrap gap-x-6">
            <.link
              navigate={~p"/agents?view=settings"}
              class="inline-flex min-h-9 items-center font-medium underline underline-offset-4"
            >Change the limits</.link>
            <.link
              navigate={~p"/models"}
              class="inline-flex min-h-9 items-center font-medium underline underline-offset-4"
            >Change the models</.link>
            <.link
              navigate={~p"/steps"}
              class="inline-flex min-h-9 items-center font-medium underline underline-offset-4"
            >Steps</.link>
          </p>
        </.card_content>
      </.card>

      <.card id="settings-schedule">
        <.card_header>
          <.card_title class="text-lg">Schedule</.card_title>
          <.card_description id="schedule-place" role="status">{@schedule.text}</.card_description>
        </.card_header>
        <.card_content class="space-y-3 text-sm">
          <.form
            :if={!@work.server? && @work.computers?}
            for={@lease_form}
            id="schedule-form"
            phx-submit="schedule"
            class="grid items-end gap-3 sm:grid-cols-[auto_1fr_auto]"
          >
            <label class="space-y-1">
              <span class="font-medium">The scheduled tasks run on</span>
              <select
                id="schedule-where"
                name="schedule[place]"
                class="h-10 w-full rounded-md border border-input bg-background px-3"
              >
                <option value="local" selected={@lease_form[:place].value == "local"}>
                  This computer
                </option>
                <option
                  value="server"
                  selected={@lease_form[:place].value == "server"}
                  disabled={Lease.refusal() != nil}
                >
                  The server, while it answers
                </option>
              </select>
            </label>
            <label class="space-y-1">
              <span class="font-medium">Address of the server</span>
              <.input
                id="schedule-server"
                field={@lease_form[:server]}
                placeholder="https://koba.example.com"
                autocomplete="off"
              />
            </label>
            <.button type="submit" id="schedule-save" variant="outline">Save</.button>
          </.form>
          <p
            :if={!@work.server? && Lease.refusal()}
            id="schedule-no-server"
            role="note"
            class="rounded-md border border-amber-500/40 bg-amber-500/10 px-3 py-2"
          >
            {Lease.refusal()} You cannot select the server.
          </p>
          <p class="text-muted-foreground">
            A task that a person starts by hand always runs on the computer of this page.
            <.link navigate={~p"/tasks"} class="underline underline-offset-4">Schedules</.link>
          </p>
        </.card_content>
      </.card>

      <.card id="settings-history">
        <.card_header>
          <.card_title class="text-lg">History</.card_title>
          <.card_description>
            The rows of the runs, the decisions, and the measurements in this database. After a move, the
            numbers of the two sides must agree.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-2 text-sm">
          <dl class="grid gap-x-4 gap-y-1 sm:grid-cols-[14rem_1fr]">
            <div :for={{table, count} <- Enum.sort(@history)} class="contents" data-history={table}>
              <dt class="text-muted-foreground">{table}</dt>
              <dd class="tabular-nums">{count}</dd>
            </div>
          </dl>
          <p class="text-muted-foreground">
            The owner moves the history one time, in a terminal:
            <code>mix koba.history export FILE</code>
            on this computer, and <code>mix koba.history import FILE</code>
            for the database of the server. A
            second import makes no copy of a row. The local database stays.
          </p>
        </.card_content>
      </.card>

      <.card id="settings-access">
        <.card_header>
          <.card_title class="text-lg">Invites, sessions, and sign out</.card_title>
        </.card_header>
        <.card_content class="space-y-3 text-sm">
          <p id="settings-invites">
            <span class="font-medium">Invites:</span>
            not available. They need the sign-in of other persons, and Koba has only the sign-in of the owner.
          </p>
          <p :if={!@work.server?} id="settings-sessions">
            <span class="font-medium">Sessions:</span>
            <.link navigate={~p"/sessions"} class="underline underline-offset-4">the sessions of the agents on this computer</.link>.
            This computer has no sign-in, so there is nothing to sign out of.
          </p>
          <div :if={@work.server?} id="settings-sessions" class="space-y-2">
            <p>
              <span class="font-medium">Sessions:</span>
              <.link navigate={~p"/sign-ins"} class="underline underline-offset-4">the tries to sign in to this server</.link>.
            </p>
            <.form for={%{}} id="settings-sign-out" action={~p"/sign-out"} method="post">
              <.button type="submit" variant="outline">Sign out</.button>
            </.form>
          </div>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
