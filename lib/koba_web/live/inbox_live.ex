defmodule KobaWeb.InboxLive do
  @moduledoc """
  The inbox of one workspace: the sources that Koba reads, the rules of the owner, and the items that wait.
  The page shows one workspace at a time, and nothing of another one. See `Koba.Inbox.Desk` and #143.
  """
  use KobaWeb, :live_view

  alias Koba.Inbox.{Adapter, Desk}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Desk.subscribe()
    {:ok, assign(socket, page_title: "Inbox", preview: nil, kind: "tracker")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    workspaces = Desk.workspaces()
    known = Enum.map(workspaces, & &1.id)
    workspace = if params["workspace"] in known, do: params["workspace"], else: hd(known)

    {:noreply,
     socket |> assign(workspaces: workspaces, workspace: workspace, preview: nil) |> load()}
  end

  defp load(socket) do
    workspace = socket.assigns.workspace

    assign(socket,
      sources: Desk.sources(workspace),
      rules: Desk.rules(workspace),
      items: Desk.items(workspace),
      repositories: Desk.repositories(workspace)
    )
  end

  @impl true
  def handle_info(:inbox_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("workspace", %{"workspace" => id}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/inbox?#{[workspace: id]}")}

  def handle_event("kind", %{"kind" => kind}, socket) do
    {:noreply, assign(socket, kind: if(kind in Adapter.kinds(), do: kind, else: "tracker"))}
  end

  # A preview only reads, so each person who sees the page can ask for it.
  def handle_event("preview", %{"id" => id}, socket) do
    case Desk.preview(socket.assigns.workspace, row(id)) do
      {:ok, rows} -> {:noreply, assign(socket, preview: {row(id), rows})}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("hide-preview", _params, socket), do: {:noreply, assign(socket, preview: nil)}

  def handle_event(_event, _params, %{assigns: %{work: %{allowed?: false} = work}} = socket) do
    text = "Only the owner can change the inbox, on the computer of Koba"
    {:noreply, put_flash(socket, :error, KobaWeb.WorkHook.refusal(work, text))}
  end

  def handle_event("add-source", params, socket) do
    settings = Map.get(params, "settings", %{})
    %{workspace: workspace, kind: kind} = socket.assigns

    {:noreply,
     said(socket, Desk.add_source(workspace, kind, params["name"], settings, params["secret"]))}
  end

  def handle_event("remove-source", %{"id" => id}, socket) do
    Desk.remove_source(socket.assigns.workspace, row(id))
    {:noreply, load(socket)}
  end

  def handle_event("turn-source", %{"id" => id, "on" => on}, socket) do
    Desk.turn_source(socket.assigns.workspace, row(id), on == "true")
    {:noreply, load(socket)}
  end

  def handle_event("read", %{"id" => id}, socket) do
    case Desk.read(socket.assigns.workspace, row(id)) do
      {:ok, new} -> {:noreply, socket |> put_flash(:info, "#{plural(new, "new item")}") |> load()}
      {:error, text} -> {:noreply, socket |> put_flash(:error, text) |> load()}
    end
  end

  def handle_event("add-rule", params, socket),
    do: {:noreply, said(socket, Desk.add_rule(socket.assigns.workspace, params))}

  def handle_event("remove-rule", %{"id" => id}, socket) do
    Desk.remove_rule(socket.assigns.workspace, row(id))
    {:noreply, load(socket)}
  end

  def handle_event("route", %{"item" => id, "repository" => repository}, socket),
    do: {:noreply, said(socket, Desk.route(socket.assigns.workspace, row(id), repository))}

  def handle_event("dismiss", %{"id" => id}, socket),
    do: {:noreply, said(socket, Desk.dismiss(socket.assigns.workspace, row(id)))}

  def handle_event("restore", %{"id" => id}, socket),
    do: {:noreply, said(socket, Desk.restore(socket.assigns.workspace, row(id)))}

  def handle_event("draft", %{"id" => id}, socket) do
    case Desk.draft(socket.assigns.workspace, row(id)) do
      {:ok, plan} -> {:noreply, push_navigate(socket, to: Koba.Planner.Source.path(plan))}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("ticket", %{"id" => id}, socket) do
    case Desk.ticket(socket.assigns.workspace, row(id)) do
      {:ok, _item} -> {:noreply, socket |> put_flash(:info, "Koba made the ticket") |> load()}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  defp said(socket, :ok), do: load(socket)
  defp said(socket, {:error, text}), do: put_flash(socket, :error, text)

  defp row(text) do
    case Integer.parse(to_string(text)) do
      {id, ""} -> id
      _ -> 0
    end
  end

  @select "h-9 rounded-md border border-input bg-background px-3 text-sm"

  @impl true
  def render(assigns) do
    assigns = assign(assigns, select: @select, kinds: Adapter.kinds())

    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Inbox</h1>
        <p class="text-sm text-muted-foreground">
          Messages and findings as proposed work, for one workspace at a time. Koba only reads a source.
          A program reads the fields, and Koba runs nothing that a message says. Koba makes a ticket by
          itself only when one of your rules says so.
        </p>
      </div>

      <form id="inbox-workspace" phx-change="workspace" class="flex items-center gap-2 text-sm">
        <label for="inbox-workspace-select" class="font-medium">Workspace</label>
        <select id="inbox-workspace-select" name="workspace" class={@select}>
          <option
            :for={workspace <- @workspaces}
            value={workspace.id}
            selected={workspace.id == @workspace}
          >
            {workspace.name}
          </option>
        </select>
      </form>

      <.card id="inbox-items">
        <.card_header>
          <.card_title class="text-lg">Items</.card_title>
          <.card_description>
            {plural(Enum.count(@items, &(&1.state in ["inbox", "proposed"])), "item")} wait for you.
            The original of each item stays in its source.
          </.card_description>
        </.card_header>
        <.card_content class="divide-y text-sm">
          <p :if={@items == []} class="text-muted-foreground">This workspace has no item.</p>
          <div
            :for={item <- @items}
            id={"inbox-item-#{item.id}"}
            data-state={item.state}
            class="space-y-2 py-3 first:pt-0 last:pb-0"
          >
            <p class="flex flex-wrap items-center gap-2">
              <.badge variant={
                if item.severity in ["critical", "high"], do: "destructive", else: "outline"
              }>
                {item.severity}
              </.badge>
              <span class="min-w-0 break-words font-medium">{item.title}</span>
              <.badge variant="secondary">{state(item.state)}</.badge>
            </p>
            <p class="text-xs text-muted-foreground">
              {item.source.name} ({item.source.kind}) · reference {item.reference}
              <span :if={item.owner}>· owner {item.owner}</span>
              <span :if={item.deadline}>· deadline {Date.to_iso8601(item.deadline)}</span>
              <span :if={item.repository}>· repository {item.repository}</span>
              <span :if={item.count > 1}>· {item.count} messages</span> · {local_time(item.last_at)}
            </p>
            <p :if={item.reason && item.state in ["inbox", "proposed"]} class="text-xs">
              {item.reason}.
            </p>
            <div
              :if={@work.allowed? and item.state in ["inbox", "proposed"]}
              class="flex flex-wrap items-center gap-2"
            >
              <form id={"inbox-route-#{item.id}"} phx-submit="route" class="flex items-center gap-2">
                <input type="hidden" name="item" value={item.id} />
                <select
                  name="repository"
                  aria-label={"The repository of item #{item.id}"}
                  class={@select}
                  required
                >
                  <option value="">Select a repository</option>
                  <option :for={name <- @repositories} value={name} selected={name == item.repository}>
                    {name}
                  </option>
                </select>
                <.button type="submit" variant="outline" size="sm">Set</.button>
              </form>
              <.button
                :if={item.repository}
                id={"inbox-draft-#{item.id}"}
                type="button"
                variant="outline"
                size="sm"
                phx-click="draft"
                phx-value-id={item.id}
              >
                Make a draft
              </.button>
              <.button
                :if={item.repository}
                id={"inbox-ticket-#{item.id}"}
                type="button"
                size="sm"
                phx-click="ticket"
                phx-value-id={item.id}
              >
                Make the ticket
              </.button>
              <.button
                id={"inbox-dismiss-#{item.id}"}
                type="button"
                variant="ghost"
                size="sm"
                phx-click="dismiss"
                phx-value-id={item.id}
              >
                Not work
              </.button>
            </div>
            <.button
              :if={@work.allowed? and item.state == "dismissed"}
              type="button"
              variant="ghost"
              size="sm"
              phx-click="restore"
              phx-value-id={item.id}
            >
              Put back
            </.button>
          </div>
        </.card_content>
      </.card>

      <.card id="inbox-sources">
        <.card_header>
          <.card_title class="text-lg">Sources</.card_title>
          <.card_description>
            Koba reads each source that is on each 10 minutes. The key of a source stays in the
            environment of Koba: give only the name of its variable. When a source takes the access
            away, Koba stops its reads.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-3 text-sm">
          <ul class="divide-y">
            <li
              :for={source <- @sources}
              id={"inbox-source-#{source.id}"}
              data-state={source.state}
              class="space-y-1 py-2"
            >
              <p class="flex flex-wrap items-center gap-2">
                <span class="font-medium">{source.name}</span>
                <.badge variant="outline">{source.kind}</.badge>
                <.badge variant={if source.state == "revoked", do: "destructive", else: "secondary"}>
                  {source_state(source.state)}
                </.badge>
                <span class="text-muted-foreground">last read {local_time(source.read_at)}</span>
                <span class="ml-auto flex flex-wrap gap-1">
                  <.button
                    type="button"
                    variant="outline"
                    size="sm"
                    phx-click="preview"
                    phx-value-id={source.id}
                  >
                    Preview
                  </.button>
                  <.button
                    :if={@work.allowed? and source.state == "on"}
                    type="button"
                    variant="outline"
                    size="sm"
                    phx-click="read"
                    phx-value-id={source.id}
                  >
                    Read now
                  </.button>
                  <.button
                    :if={@work.allowed?}
                    type="button"
                    variant="outline"
                    size="sm"
                    phx-click="turn-source"
                    phx-value-id={source.id}
                    phx-value-on={to_string(source.state != "on")}
                  >
                    {if source.state == "on", do: "Turn off", else: "Turn on"}
                  </.button>
                  <.button
                    :if={@work.allowed?}
                    type="button"
                    variant="ghost"
                    size="sm"
                    phx-click="remove-source"
                    phx-value-id={source.id}
                    data-confirm={"Remove the source #{source.name} and its items?"}
                  >
                    Remove
                  </.button>
                </span>
              </p>
              <p :if={source.error} class="text-xs text-red-700 dark:text-red-400">{source.error}</p>
              <div
                :if={match?({id, _} when id == source.id, @preview)}
                id={"inbox-preview-#{source.id}"}
                class="space-y-1 rounded-lg border bg-muted/40 p-3"
              >
                <p class="font-medium">
                  What a read gives now. Koba wrote nothing.
                  <button type="button" class="underline underline-offset-2" phx-click="hide-preview">
                    Hide
                  </button>
                </p>
                <p :if={elem(@preview, 1) == []} class="text-muted-foreground">
                  The source has no message.
                </p>
                <ul class="space-y-1">
                  <li :for={row <- elem(@preview, 1)} class="break-words">
                    <span class="font-medium">{row.title}</span>
                    <span class="text-muted-foreground">
                      · {row.severity}
                      <span :if={row.owner}>· owner {row.owner}</span>
                      <span :if={row.deadline}>· deadline {Date.to_iso8601(row.deadline)}</span>
                      · {would(row)}
                    </span>
                  </li>
                </ul>
              </div>
            </li>
          </ul>
          <p :if={@sources == []} class="text-muted-foreground">This workspace has no source.</p>

          <form
            :if={@work.allowed?}
            id="inbox-kind"
            phx-change="kind"
            class="flex items-center gap-2"
          >
            <label for="inbox-kind-select" class="font-medium">A new source of the kind</label>
            <select id="inbox-kind-select" name="kind" class={@select}>
              <option :for={kind <- @kinds} value={kind} selected={kind == @kind}>{kind}</option>
            </select>
          </form>
          <form
            :if={@work.allowed?}
            id="inbox-source-form"
            phx-submit="add-source"
            class="flex flex-wrap items-end gap-3"
          >
            <div class="space-y-1">
              <label for="inbox-source-name" class="font-medium">Name</label>
              <.input id="inbox-source-name" type="text" name="name" value="" maxlength="60" required />
            </div>
            <div :for={{field, text} <- Adapter.fields(@kind)} class="space-y-1">
              <label for={"inbox-source-#{field}"} class="font-medium">{text}</label>
              <.input
                id={"inbox-source-#{field}"}
                type="text"
                name={"settings[#{field}]"}
                value=""
                required
              />
            </div>
            <div class="space-y-1">
              <label for="inbox-source-secret" class="font-medium">The variable with the key</label>
              <.input
                id="inbox-source-secret"
                type="text"
                name="secret"
                value=""
                placeholder="SLACK_TOKEN"
                autocomplete="off"
              />
            </div>
            <.button type="submit" size="sm">Add the source</.button>
          </form>
        </.card_content>
      </.card>

      <.card id="inbox-rules">
        <.card_header>
          <.card_title class="text-lg">Rules</.card_title>
          <.card_description>
            A rule sends the messages with its words to one repository of this workspace. When no rule
            matches, or rules for different repositories match, the item waits in the inbox.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-3 text-sm">
          <ul class="divide-y">
            <li
              :for={rule <- @rules}
              id={"inbox-rule-#{rule.id}"}
              class="flex flex-wrap items-center gap-2 py-2"
            >
              <span>
                {if rule.words == "", do: "Each message", else: "Messages with \"#{rule.words}\""}
                {if rule.sender != "", do: "from #{rule.sender}"}
                {if rule.source_id, do: "of #{source_name(@sources, rule.source_id)}"} → {rule.repository}: {action(
                  rule.action
                )}
              </span>
              <.button
                :if={@work.allowed?}
                type="button"
                variant="ghost"
                size="sm"
                class="ml-auto"
                phx-click="remove-rule"
                phx-value-id={rule.id}
              >
                Remove
              </.button>
            </li>
          </ul>
          <p :if={@rules == []} class="text-muted-foreground">This workspace has no rule.</p>
          <form
            :if={@work.allowed?}
            id="inbox-rule-form"
            phx-submit="add-rule"
            class="flex flex-wrap items-end gap-3"
          >
            <div class="space-y-1">
              <label for="inbox-rule-words" class="font-medium">Words</label>
              <.input id="inbox-rule-words" type="text" name="words" value="" maxlength="200" />
            </div>
            <div class="space-y-1">
              <label for="inbox-rule-sender" class="font-medium">Sender</label>
              <.input id="inbox-rule-sender" type="text" name="sender" value="" maxlength="60" />
            </div>
            <div class="space-y-1">
              <label for="inbox-rule-source" class="font-medium">Source</label>
              <select id="inbox-rule-source" name="source" class={@select}>
                <option value="">Each source</option>
                <option :for={source <- @sources} value={source.id}>{source.name}</option>
              </select>
            </div>
            <div class="space-y-1">
              <label for="inbox-rule-repository" class="font-medium">Repository</label>
              <select id="inbox-rule-repository" name="repository" class={@select} required>
                <option :for={name <- @repositories} value={name}>{name}</option>
              </select>
            </div>
            <div class="space-y-1">
              <label for="inbox-rule-action" class="font-medium">Koba then</label>
              <select id="inbox-rule-action" name="action" class={@select}>
                <option :for={name <- Desk.actions()} value={name}>{action(name)}</option>
              </select>
            </div>
            <.button type="submit" size="sm">Add the rule</.button>
          </form>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end

  defp state("inbox"), do: "Waits for you"
  defp state("proposed"), do: "Has a repository"
  defp state("ticket"), do: "Is a ticket"
  defp state(_dismissed), do: "Not work"

  defp source_state("on"), do: "On"
  defp source_state("off"), do: "Off"
  defp source_state(_revoked), do: "Access taken away"

  defp action("ticket"), do: "makes the ticket"
  defp action("draft"), do: "makes a draft"
  defp action(_inbox), do: "keeps it in the inbox"

  defp would(%{action: "inbox", repository: nil}), do: "would wait in the inbox"
  defp would(%{action: "inbox", repository: name}), do: "would wait in the inbox, for #{name}"
  defp would(%{action: action, repository: name}), do: "Koba #{action(action)} in #{name}"

  defp source_name(sources, id) do
    case Enum.find(sources, &(&1.id == id)) do
      nil -> "a removed source"
      source -> source.name
    end
  end
end
