defmodule KobaWeb.TriageLive do
  @moduledoc "The problems that the triage found, with their drafts and the rule of each repository. See issue 12."
  use KobaWeb, :live_view

  alias Koba.{Tasks, Triage, Workspace}
  alias Koba.Tasks.Program

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Triage.subscribe()
      Tasks.subscribe()
    end

    {:ok, socket |> assign(page_title: "Triage", show: "open") |> load()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    show = if params["show"] in ~w(open ignored all), do: params["show"], else: "open"
    {:noreply, socket |> assign(show: show) |> load()}
  end

  # This page has no check of a person. On a server, nobody starts a task or makes a ticket.
  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{server?: true}}} = socket),
    do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  def handle_event("run", params, socket) do
    choice = if params["dry"] == "true", do: %{"dry_run" => true}

    socket =
      case Tasks.find(Triage.id()) do
        nil ->
          put_flash(socket, :error, "The tasks of Koba are not on")

        task ->
          case Tasks.start(task, choice) do
            {:ok, :started} -> put_flash(socket, :info, "The triage started")
            {:ok, :queued} -> put_flash(socket, :info, "The triage waits for its turn")
            {:error, message} -> put_flash(socket, :error, message)
          end
      end

    {:noreply, load(socket)}
  end

  def handle_event("dry-run", %{"on" => on}, socket) do
    Triage.set_dry_run(on == "true")
    {:noreply, load(socket)}
  end

  def handle_event("rule", %{"repository" => repository, "on" => on}, socket) do
    socket =
      case Triage.set_auto_ticket(repository, on == "true") do
        :ok -> socket
        {:error, message} -> put_flash(socket, :error, message)
      end

    {:noreply, load(socket)}
  end

  def handle_event("ticket", %{"id" => id}, socket) do
    case Triage.ticket(id) do
      {:ok, item} ->
        {:noreply, socket |> put_flash(:info, "The ticket is #{item.number}") |> load()}

      {:error, message} ->
        {:noreply, socket |> put_flash(:error, message) |> load()}
    end
  end

  def handle_event("draft", %{"id" => id}, socket) do
    case Triage.draft(id) do
      {:ok, plan} -> {:noreply, push_navigate(socket, to: Koba.Planner.Source.path(plan))}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("ignore", %{"id" => id}, socket) do
    Triage.ignore(id)
    {:noreply, load(socket)}
  end

  def handle_event("again", %{"id" => id}, socket) do
    Triage.again(id)
    {:noreply, load(socket)}
  end

  @impl true
  def handle_info(:triage_changed, socket), do: {:noreply, KobaWeb.Refresh.soon(socket, &load/1)}

  def handle_info({:task_changed, _}, socket),
    do: {:noreply, KobaWeb.Refresh.soon(socket, &load/1)}

  def handle_info(:refresh, socket), do: {:noreply, KobaWeb.Refresh.due(socket, &load/1)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp load(socket) do
    states =
      case socket.assigns.show do
        "open" -> ~w(new triaged known ticket)
        "ignored" -> ~w(ignored)
        "all" -> nil
      end

    {runs, _count} = Tasks.history(Triage.id(), 1)
    last = Program.last_result(Triage.id())

    assign(socket,
      events: states |> Triage.events() |> Triage.with_tickets(),
      dry?: Triage.dry_run?(),
      rule: Triage.auto_ticket(),
      sentry: Triage.Sentry.text(),
      repositories: for(entry <- Workspace.config()["repositories"], do: entry["repository"]),
      run: List.first(runs),
      last: last
    )
  end

  defp state_text("new"), do: "No triage yet"
  defp state_text("triaged"), do: "Draft"
  defp state_text("known"), do: "Known problem"
  defp state_text("ticket"), do: "Ticket"
  defp state_text("ignored"), do: "Ignored"

  defp origin("actions"), do: "GitHub Actions"
  defp origin("sentry"), do: "Sentry"
  defp origin("check"), do: "Check of Koba"
  defp origin("issue"), do: "New issue"
  defp origin(other), do: other

  @fields [
    {"For whom", "for_whom"},
    {"Probable cause", "cause"},
    {"Evidence", "evidence"},
    {"How to see it again", "see_again"},
    {"Next step", "next_step"},
    {"What is missing", "missing"}
  ]

  defp fields(triage),
    do:
      for(
        {name, key} <- @fields,
        value = triage[key],
        is_binary(value) and value != "",
        do: {name, value}
      )

  attr :event, :map, required: true
  attr :ticket, :map, default: nil
  attr :act?, :boolean, required: true

  defp event(assigns) do
    assigns = assign(assigns, triage: assigns.event.triage || %{})

    ~H"""
    <li id={"event-#{@event.id}"} data-state={@event.state} class="space-y-2 py-4">
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div class="min-w-0">
          <p class="font-medium break-words">{@triage["broken"] || @event.title}</p>
          <p class="text-xs text-muted-foreground break-words">
            {@event.repository} · {Enum.map_join(@event.sources, " and ", &origin/1)} · {plural(
              @event.count,
              "time"
            )} · last {local_time(@event.last_at)}
            <span :if={@event.version}>· {@event.version}</span>
          </p>
          <p :if={@triage["broken"]} class="text-xs text-muted-foreground break-words">
            {@event.title}
          </p>
        </div>
        <div class="flex shrink-0 flex-wrap items-center gap-2">
          <.badge variant="outline" data-severity={@triage["severity"]}>
            {state_text(@event.state)}{if @triage["severity"], do: ", " <> @triage["severity"]}
          </.badge>
          <a
            :if={@event.url}
            href={@event.url}
            target="_blank"
            rel="noopener noreferrer"
            class="text-xs underline underline-offset-4"
          >Source</a>
        </div>
      </div>

      <dl :if={fields(@triage) != []} class="grid gap-x-4 gap-y-1 text-sm sm:grid-cols-[11rem_1fr]">
        <%= for {name, value} <- fields(@triage) do %>
          <dt class="text-muted-foreground">{name}</dt>
          <dd class="break-words whitespace-pre-line">{value}</dd>
        <% end %>
      </dl>
      <p :if={@triage["error"]} class="text-sm text-red-700 dark:text-red-400 break-words">
        The model gave no triage: {@triage["error"]}. Koba tries again in the next run.
      </p>
      <p :if={@event.known_issue} class="text-sm break-words">
        Issue {@event.known_issue} already has this problem.
        <span :if={@triage["comment"]} class="text-muted-foreground">
          Comment of Koba: {@triage["comment"]}
        </span>
      </p>
      <p :if={@ticket && @ticket.number} class="text-sm">
        Ticket <a
          href={@ticket.url}
          target="_blank"
          rel="noopener noreferrer"
          class="underline underline-offset-4"
        >{@ticket.number}</a>: {Koba.Planner.Item.text(@ticket.state)}.
      </p>
      <p :if={@ticket && @ticket.error} class="text-sm text-red-700 dark:text-red-400 break-words">
        {@ticket.error}
      </p>

      <div :if={@act?} class="flex flex-wrap gap-2">
        <.button
          :if={@event.state in ["triaged", "new"] and !(@ticket && @ticket.number)}
          id={"ticket-#{@event.id}"}
          size="sm"
          phx-click="ticket"
          phx-value-id={@event.id}
          phx-disable-with="Koba makes the ticket"
        >
          <.lucide name="lucide-ticket-plus" class="mr-1.5 size-3.5" /> Make a ticket
        </.button>
        <.button
          :if={@event.state in ["triaged", "new"] and !(@ticket && @ticket.number)}
          id={"draft-#{@event.id}"}
          size="sm"
          variant="outline"
          phx-click="draft"
          phx-value-id={@event.id}
        >
          {if @ticket, do: "Open the draft", else: "Make a draft"}
        </.button>
        <.button
          :if={@event.state != "ignored"}
          id={"ignore-#{@event.id}"}
          size="sm"
          variant="ghost"
          phx-click="ignore"
          phx-value-id={@event.id}
        >
          Ignore
        </.button>
        <.button
          :if={@event.state == "ignored"}
          id={"again-#{@event.id}"}
          size="sm"
          variant="outline"
          phx-click="again"
          phx-value-id={@event.id}
        >
          Triage it again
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
          <h1 class="text-2xl font-semibold tracking-tight">Triage</h1>
          <p class="text-sm text-muted-foreground">
            The problems that Koba found in all repositories: failed runs of GitHub Actions, open errors of
            Sentry, failed checks of Koba, and new issues. A model triages at most {Triage.sessions()} of them in one run, the worst
            first. A triage is a draft, and it starts no correction.
          </p>
          <p id="sentry-source" class="text-sm text-muted-foreground">{@sentry}</p>
          <.link
            id="triage-task"
            navigate={~p"/tasks/#{Triage.id()}"}
            class="mt-2 inline-flex items-center gap-1.5 text-sm font-medium underline-offset-4 hover:underline"
          >
            <.lucide name="lucide-clock" class="size-4" />
            {if @run,
              do: "Last run: #{Tasks.Run.text(@run.state)}, #{local_time(@run.started_at)}",
              else: "No run yet"}
          </.link>
        </div>
        <div :if={!@work.server?} class="flex flex-wrap gap-2">
          <.button
            id="run-triage"
            phx-click="run"
            disabled={@run != nil and @run.state == "running"}
          >
            <.lucide name="lucide-play" class="mr-1.5 size-3.5" /> Triage now
          </.button>
          <.button
            id="dry-run-now"
            variant="outline"
            phx-click="run"
            phx-value-dry="true"
            disabled={@run != nil and @run.state == "running"}
          >
            Dry run now
          </.button>
        </div>
      </div>

      <.no_work_here :if={@work.server?} />

      <.card :if={@last && @last.result["dry_run"]} id="dry-result">
        <.card_header>
          <.card_title class="text-lg">The last dry run</.card_title>
          <.card_description>
            {local_time(@last.started_at)}. Koba found {plural(@last.result["found"] || 0, "problem")}. It
            started no session, and it wrote nothing.
          </.card_description>
        </.card_header>
        <.card_content>
          <p :if={(@last.result["would_triage"] || []) == []} class="text-sm text-muted-foreground">
            No problem needs a triage now.
          </p>
          <ul
            :if={(@last.result["would_triage"] || []) != []}
            class="list-disc space-y-1 pl-5 text-sm"
          >
            <li :for={event <- @last.result["would_triage"]} class="break-words">
              A model would triage: {event["title"]} ({event["repository"]})
            </li>
          </ul>
          <p :if={(@last.result["wait"] || 0) > 0} class="mt-2 text-sm text-muted-foreground">
            {plural(@last.result["wait"], "more problem")} would wait for a later run.
          </p>
        </.card_content>
      </.card>

      <.alert
        :if={@last && (@last.result["source_errors"] || []) != []}
        id="source-errors"
        variant="destructive"
      >
        <.lucide name="lucide-circle-exclamation-point" />
        <.alert_title>Koba could not read all sources in the last run.</.alert_title>
        <.alert_description>
          <p :for={error <- Enum.take(@last.result["source_errors"], 5)} class="break-words">
            {error}
          </p>
        </.alert_description>
      </.alert>

      <nav class="flex gap-2" aria-label="State">
        <.link
          :for={
            {text, show, path} <- [
              {"Open", "open", ~p"/triage"},
              {"Ignored", "ignored", ~p"/triage?show=ignored"},
              {"All", "all", ~p"/triage?show=all"}
            ]
          }
          patch={path}
          aria-current={@show == show && "page"}
          class={
            button_variant(%{variant: if(@show == show, do: "secondary", else: "ghost"), size: "sm"})
          }
        >
          {text}
        </.link>
      </nav>

      <.card id="events">
        <.card_content class="px-6 py-2">
          <ul :if={@events != []} class="divide-y">
            <.event
              :for={{event, ticket} <- @events}
              event={event}
              ticket={ticket}
              act?={!@work.server?}
            />
          </ul>
          <p :if={@events == []} id="no-events" class="py-3 text-sm text-muted-foreground">
            There is no problem here.
          </p>
        </.card_content>
      </.card>

      <.card :if={!@work.server?} id="rules">
        <.card_header>
          <.card_title class="text-lg">Rules</.card_title>
          <.card_description>
            In a dry run, Koba reads the sources and says what it would do. A repository with the rule gets
            the ticket of a new problem in its backlog without your click. No rule starts a correction.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <div id="dry-run" data-on={to_string(@dry?)} class="flex items-center justify-between gap-4">
            <p class="text-sm">
              <span class="font-medium">Each run is a dry run</span>
              <span class="block text-xs text-muted-foreground">
                {if @dry?,
                  do: "On: the scheduled runs write nothing.",
                  else: "Off: the scheduled runs keep the events and make the drafts."}
              </span>
            </p>
            <.button
              id="dry-run-switch"
              size="sm"
              variant="outline"
              role="switch"
              aria-checked={to_string(@dry?)}
              phx-click="dry-run"
              phx-value-on={to_string(!@dry?)}
            >
              {if @dry?, do: "Turn off", else: "Turn on"}
            </.button>
          </div>
          <ul class="divide-y">
            <li
              :for={repository <- @repositories}
              id={"rule-" <> slug(repository)}
              data-on={to_string(repository in @rule)}
              class="flex items-center justify-between gap-4 py-2"
            >
              <p class="min-w-0 text-sm break-words">
                {repository}
                <span class="block text-xs text-muted-foreground">
                  {if repository in @rule,
                    do: "Koba makes the ticket by itself.",
                    else: "You make the ticket with a click."}
                </span>
              </p>
              <.button
                size="sm"
                variant="outline"
                role="switch"
                aria-checked={to_string(repository in @rule)}
                aria-label={"Koba makes the tickets of #{repository} by itself"}
                phx-click="rule"
                phx-value-repository={repository}
                phx-value-on={to_string(repository not in @rule)}
              >
                {if repository in @rule, do: "Turn off", else: "Turn on"}
              </.button>
            </li>
          </ul>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
