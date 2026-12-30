defmodule KobaWeb.NoticesLive do
  @moduledoc "All kept notifications, and the setting for Discord. See `docs/specs/k49-notifications-and-discord.md`."
  use KobaWeb, :live_view

  import KobaWeb.NoticeComponents

  alias Koba.{Notices, ServerMode, Workspace}
  alias Koba.Notices.Discord
  alias Koba.Planner.Source
  alias Koba.Tasks.Publisher

  @shown 200

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: "Notifications")}

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, socket |> assign(done?: params["show"] == "done") |> load()}

  @impl true
  def handle_info(:notices_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  # Discord gets messages only from a computer where agents work, and only the owner permits them.
  @impl true
  def handle_event(event, _params, %{assigns: %{work: %{allowed?: false} = work}} = socket)
      when event in ["discord", "discord-again"] do
    text = "Koba does not know you, so it changes nothing"
    {:noreply, put_flash(socket, :error, if(work.server?, do: ServerMode.text(), else: text))}
  end

  def handle_event("discord", %{"repository" => name, "on" => on}, socket) do
    # Only a repository of koba.json.
    if Enum.any?(socket.assigns.projects, &(&1.repository == name)),
      do: Discord.turn(name, on == "true")

    {:noreply, load(socket)}
  end

  def handle_event("discord-again", %{"id" => id}, socket) do
    with {:ok, id} <- Ecto.Type.cast(:id, id), do: Discord.again(id)
    {:noreply, load(socket)}
  end

  # A second click opens the first draft. Only the owner adds the draft to a tracker.
  # A notification without a repository gets the repository that the owner selects (#88).
  # A server starts no program and changes nothing there. See `docs/specs/k36-sign-in-to-the-server.md`.
  def handle_event("draft", _params, %{assigns: %{work: %{server?: true}}} = socket),
    do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  def handle_event("draft", %{"notice" => id} = params, socket),
    do: handle_event("draft", params |> Map.delete("notice") |> Map.put("id", id), socket)

  def handle_event("draft", %{"id" => id} = params, socket) do
    repository = if params["repository"] in [nil, ""], do: nil, else: params["repository"]

    with {:ok, id} <- Ecto.Type.cast(:id, id),
         %{} = notice <- Notices.get(id),
         {:ok, plan, _new} <- Source.draft(Source.of_notice(notice), repository) do
      {:noreply, push_navigate(socket, to: Source.path(plan))}
    else
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
      _ -> {:noreply, put_flash(socket, :error, "Koba does not have this notification any more")}
    end
  end

  defp load(%{assigns: %{done?: done?, work: work}} = socket) do
    config = Workspace.config()

    assign(socket,
      notices: if(done?, do: Notices.done(@shown), else: Notices.open(@shown)),
      projects: if(work.server?, do: [], else: Discord.projects()),
      # The repositories that can get a ticket for a notification without a repository.
      choices: if(work.server?, do: [], else: Source.repositories(%{})),
      problem: Publisher.problem(config),
      phone?: get_in(config, ["discord", "page"]) != nil
    )
  end

  # Only a notification without a repository needs the select, and only when more than one can get it.
  defp select?(%{repository: "" <> _}, _choices), do: false
  defp select?(_notice, choices), do: length(choices) > 1

  defp first?(project), do: project.on? or match?({:thread, _}, project.place)

  defp place({:thread, name}), do: "Thread: #{name}"
  defp place(:feed), do: "No thread of its own, so it goes to the feed"
  defp place(nil), do: "No thread in koba.json"

  attr :message, :map, required: true
  attr :act?, :boolean, required: true

  defp delivery(assigns) do
    assigns = assign(assigns, link: Discord.link(assigns.message))

    ~H"""
    <div data-delivery={@message.state} class="text-xs text-muted-foreground">
      <%= case @message.state do %>
        <% "delivered" -> %>
          Discord:
          <a
            href={@link}
            target="_blank"
            rel="noopener noreferrer"
            class="underline underline-offset-4"
          >delivered {local_time(@message.delivered_at)}</a>
        <% "waiting" -> %>
          Discord: {if @message.error,
            do: "not delivered yet. #{@message.error}. Koba tries again.",
            else: "Koba sends it now."}
        <% "failed" -> %>
          <p class="break-words text-red-700 dark:text-red-400">
            Discord: not delivered. {@message.error}.
          </p>
          <.button
            :if={@act?}
            id={"again-#{@message.id}"}
            variant="outline"
            size="sm"
            class="mt-1"
            phx-click="discord-again"
            phx-value-id={@message.id}
          >
            Try again
          </.button>
        <% _ -> %>
          Discord: not sent, because it was not necessary any more.
      <% end %>
    </div>
    """
  end

  attr :project, :map, required: true
  attr :act?, :boolean, required: true

  defp project(assigns) do
    ~H"""
    <li
      id={"discord-" <> slug(@project.repository)}
      data-on={to_string(@project.on?)}
      class="flex items-center justify-between gap-4 py-3"
    >
      <div class="min-w-0 text-sm">
        <p class="font-medium break-words">{@project.repository}</p>
        <p class="text-xs text-muted-foreground">
          {place(@project.place)}. {if @project.private?,
            do: "Private: the number, the kind, and the links.",
            else: "Public: the ticket, the question, and the link."}
        </p>
      </div>
      <div class="flex shrink-0 items-center gap-3 text-sm">
        <span>{if @project.on?, do: "On", else: "Off"}</span>
        <.button
          :if={@act?}
          variant="outline"
          size="sm"
          phx-click="discord"
          phx-value-repository={@project.repository}
          phx-value-on={to_string(not @project.on?)}
          disabled={not @project.on? and @project.place == nil}
          aria-label={"Turn #{if @project.on?, do: "off", else: "on"} Discord for #{@project.repository}"}
        >
          {if @project.on?, do: "Turn off", else: "Turn on"}
        </.button>
      </div>
    </li>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 class="text-2xl font-semibold tracking-tight">Notifications</h1>
          <p class="text-sm text-muted-foreground">
            Koba keeps each one until you act. It deletes the done ones after 90 days.
          </p>
        </div>
        <.button
          :if={@work.computers? and not @done? and @notices != []}
          id="notices-done"
          variant="outline"
          size="sm"
          phx-click="notices-done"
        >
          Mark all as done
        </.button>
      </div>

      <KobaWeb.BrowserNotices.browser_notices
        by={@work.notices.by}
        act?={@work.computers?}
        server?={@work.server?}
      />

      <nav class="flex gap-2" aria-label="State">
        <.link
          :for={
            {text, done?, path} <- [
              {"Open", false, ~p"/notifications"},
              {"Done", true, ~p"/notifications?show=done"}
            ]
          }
          patch={path}
          aria-current={@done? == done? && "page"}
          class={
            button_variant(%{
              variant: if(@done? == done?, do: "secondary", else: "ghost"),
              size: "sm"
            })
          }
        >
          {text}
        </.link>
      </nav>

      <.card id="notices">
        <.card_content class="px-6 py-3">
          <ul :if={@notices != []} class="divide-y">
            <.notice_row
              :for={notice <- @notices}
              notice={notice}
              act?={@work.computers?}
              place="page"
            >
              <.delivery :if={notice.message} message={notice.message} act?={@work.allowed?} />
              <form
                :if={!@work.server? and !@done? and select?(notice, @choices)}
                id={"draft-form-#{notice.id}"}
                phx-submit="draft"
                class="mt-1 flex flex-wrap items-center gap-2"
              >
                <input type="hidden" name="notice" value={notice.id} />
                <label class="sr-only" for={"draft-repository-#{notice.id}"}>
                  The repository of the ticket
                </label>
                <select
                  id={"draft-repository-#{notice.id}"}
                  name="repository"
                  required
                  class="h-9 rounded-md border border-input bg-background px-2 text-sm"
                >
                  <option value="">Select the repository</option>
                  <option :for={name <- @choices} value={name}>{name}</option>
                </select>
                <.button type="submit" id={"draft-notice-#{notice.id}"} variant="outline" size="sm">
                  <.lucide name="lucide-file-plus" class="mr-1.5 size-3.5" /> Make a draft of a ticket
                </.button>
              </form>
              <.button
                :if={!@work.server? and !@done? and !select?(notice, @choices)}
                id={"draft-notice-#{notice.id}"}
                variant="outline"
                size="sm"
                class="mt-1"
                phx-click="draft"
                phx-value-id={notice.id}
              >
                <.lucide name="lucide-file-plus" class="mr-1.5 size-3.5" /> Make a draft of a ticket
              </.button>
              <.delivery
                :if={notice.answer && notice.answer.state == "failed"}
                message={notice.answer}
                act?={@work.allowed?}
              />
            </.notice_row>
          </ul>
          <p :if={@notices == []} class="py-3 text-sm text-muted-foreground">
            {if @done?, do: "There is no done notification.", else: "Nothing waits for you."}
          </p>
        </.card_content>
      </.card>

      <.card :if={@projects != []} id="discord">
        <.card_header>
          <.card_title class="text-lg">Questions in Discord</.card_title>
          <.card_description>
            When a run needs your answer or stops with an error, Koba sends a message to the thread of
            the repository. It sends another one when you have nothing to do any more. It is off until you turn it
            on, and it is then on for all runs of this repository. You answer in Koba.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <.alert :if={@problem} id="discord-problem" variant="destructive">
            <.lucide name="lucide-circle-exclamation-point" />
            <.alert_title>{@problem}.</.alert_title>
          </.alert>
          <p :if={!@problem and !@phone?} id="no-page" class="text-sm text-muted-foreground">
            The messages have no link, because "discord" in koba.json has no "page": the https address of
            Koba on your private network.
          </p>
          <ul class="divide-y">
            <.project
              :for={project <- @projects}
              :if={first?(project)}
              project={project}
              act?={@work.allowed?}
            />
          </ul>
          <details
            :if={not Enum.all?(@projects, &first?/1)}
            id="discord-others"
            phx-mounted={JS.ignore_attributes("open")}
          >
            <summary class="cursor-pointer text-sm font-medium">
              Repositories without a thread ({Enum.count(@projects, &(not first?(&1)))})
            </summary>
            <ul class="divide-y">
              <.project
                :for={project <- @projects}
                :if={not first?(project)}
                project={project}
                act?={@work.allowed?}
              />
            </ul>
          </details>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
