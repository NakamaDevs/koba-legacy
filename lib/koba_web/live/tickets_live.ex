defmodule KobaWeb.TicketsLive do
  use KobaWeb, :live_view

  alias Koba.{Board, Cleanup, Observer, Pulls, Tasks, Trackers, Unplaced, Workspace}

  # The tickets of one project in the card of the tickets with no repository.
  @unplaced 20

  # A browser needs seconds for a table with a thousand tickets.
  @limit 150

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Observer.subscribe()
      Workspace.subscribe()
      Cleanup.subscribe()
      Pulls.subscribe()
      Tasks.subscribe()
    end

    {:ok, socket |> assign(page_title: "Tickets", rest_timer: nil) |> rest()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    only = params |> Map.get("repos", "") |> String.split(",", trim: true) |> Enum.uniq()

    {:noreply,
     socket
     |> assign(only: only, all?: params["all"] == "true", choice: choice(params))
     |> load()}
  end

  @impl true
  def handle_event("read_now", _params, socket) do
    socket =
      case "read-tickets" |> Tasks.find() |> Tasks.start() do
        {:error, message} -> put_flash(socket, :error, message)
        {:ok, _} -> clear_flash(socket)
      end

    {:noreply, rest(socket)}
  end

  @impl true
  def handle_info(event, socket)
      when event in [:observed, :workspace_observed, :cleanup_observed, :pulls_observed],
      do: {:noreply, load(socket)}

  def handle_info(event, socket) when event in [:read_rest, {:task_changed, "read-tickets"}],
    do: {:noreply, rest(socket)}

  def handle_info({:task_changed, _}, socket), do: {:noreply, socket}

  # When Koba can read the tickets again. Nothing says that this time came, so a timer looks again.
  defp rest(socket) do
    if timer = socket.assigns.rest_timer, do: Process.cancel_timer(timer)
    rest = "read-tickets" |> Tasks.find() |> Tasks.rest()

    timer =
      if connected?(socket) && rest && rest.until do
        wait = max(DateTime.diff(rest.until, DateTime.utc_now(), :millisecond), 0)
        Process.send_after(self(), :read_rest, wait)
      end

    assign(socket, rest: rest, rest_timer: timer)
  end

  defp load(socket) do
    only = socket.assigns.only
    board = Board.report(only)
    unknown = Enum.reject(only, &Board.selected?(&1, board.names))
    report = Workspace.report()

    assign(socket,
      report: board,
      others:
        if(only == [],
          do: board.names,
          else: board.names -- Enum.filter(board.names, &Board.selected?(&1, only))
        ),
      unknown: if(only == [], do: [], else: Enum.map(unknown, &{&1, linear(report, &1)})),
      many?: length(board.repositories) > 1,
      done: Cleanup.report(only),
      closed: Cleanup.open_pulls(only, board.tickets),
      # They belong to no repository, so a selection never has them.
      unplaced: if(only == [], do: Unplaced.report(board.tickets)),
      failures: Enum.filter(Observer.failures(), &Board.selected?(&1.repository, only)),
      config_error: report.config_error,
      key_missing?: Trackers.key_missing?(report.config)
    )
  end

  defp linear(report, name),
    do:
      Enum.find_value(
        report.repositories,
        &(Board.selected?(&1.repository, [name]) && &1.linear_projects == [] && &1.linear)
      )

  defp toggle(only, name) do
    if only != [] and Board.selected?(name, only),
      do: Enum.reject(only, &Board.selected?(&1, [name])),
      else: only ++ [name]
  end

  defp missing(%{missing_releases: []}), do: nil
  defp missing(%{missing_releases: missing}), do: Enum.join(missing, ", ")

  @impl true
  def render(assigns) do
    # Not with the name of the saved value: LiveView would compare it with that one, and not with the
    # last one on the page.
    board = Board.with_agents(assigns.report, assigns.work)
    %{shown: shown, waiting: waiting} = Board.list(board, assigns.choice)
    tickets = if assigns.all?, do: shown, else: Enum.take(shown, @limit)

    assigns =
      assign(assigns,
        board: board,
        waiting: waiting,
        count: length(shown),
        here:
          choice_path(
            "/tickets",
            assigns.choice,
            assigns.only,
            if(assigns.all?, do: [all: true], else: [])
          ),
        tickets: tickets
      )

    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">
          {if @only == [], do: "All tickets", else: Enum.join(@only, ", ")}
        </h1>
        <p id="last-good-read" class="text-sm text-muted-foreground">
          Last good read: {read_time(@board.read_at)}
        </p>
        <div class="my-2 flex flex-wrap items-center gap-x-3 gap-y-1">
          <.button
            id="read-now"
            size="sm"
            variant="outline"
            class="gap-1.5"
            phx-click="read_now"
            disabled={@rest != nil}
          >
            <.lucide name="lucide-refresh-cw" /> Read now
          </.button>
          <p :if={@rest} id="read-rest" class="text-sm text-muted-foreground" role="status">
            {@rest.text}
          </p>
        </div>
        <.link
          id="plan-link"
          navigate={plan_path(@only)}
          class="text-sm underline underline-offset-4"
        >
          Plan new work
        </.link>
      </div>

      <nav id="filter" aria-label="Repositories" class="flex flex-wrap gap-2">
        <.link
          patch={choice_path(~p"/tickets", @choice)}
          aria-current={@only == [] && "true"}
          class={button_variant(%{variant: chip(@only == []), size: "sm"})}
        >
          All
        </.link>
        <.link
          :for={name <- @only}
          patch={choice_path(~p"/tickets", @choice, toggle(@only, name))}
          aria-current="true"
          class={button_variant(%{variant: "default", size: "sm"})}
        >
          {name}
        </.link>
        <details id="more-repositories" class="w-full" phx-mounted={JS.ignore_attributes("open")}>
          <summary class="cursor-pointer py-1 text-sm">
            Add a repository ({length(@others)})
          </summary>
          <div class="mt-2 flex flex-wrap gap-2">
            <.link
              :for={name <- @others}
              patch={choice_path(~p"/tickets", @choice, toggle(@only, name))}
              class={button_variant(%{variant: "outline", size: "sm"})}
            >
              {name}
            </.link>
          </div>
        </details>
      </nav>

      <.cycle_filter
        page={~p"/tickets"}
        choice={@choice}
        repositories={@only}
        tickets={@board.tickets}
      />

      <.config_notice error={@config_error} />

      <.no_linear_key missing?={@key_missing?} />
      <.no_answer failures={@failures} />

      <.alert :if={@unknown != []} id="no-tickets">
        <.lucide name="lucide-info" />
        <.alert_title>Not every selected repository has tickets in Koba</.alert_title>
        <.alert_description>
          <p :for={{name, linear} <- @unknown}>
            {name}:
            <span :if={linear}>its tickets are in Linear ({linear}), but <code>koba.json</code>
            does not have this project. Run <code>mix koba.setup</code>.</span>
            <span :if={!linear}>it has no open ticket.</span>
          </p>
        </.alert_description>
      </.alert>

      <.closed_with_pulls tickets={@closed} />

      <.waiting_card tickets={@waiting} repository?={@many?} work={@work} />

      <.card id="tickets">
        <.card_header>
          <.card_title class="text-lg">
            {if @count == length(@board.tickets),
              do: "All open tickets",
              else: "Tickets of the current cycle"} ({@count})
          </.card_title>
        </.card_header>
        <.card_content class="overflow-x-auto">
          <.table class="[&_th]:px-3 [&_td]:px-3">
            <.table_header>
              <.table_row>
                <.table_head>Ticket</.table_head>
                <.table_head>State</.table_head>
                <.table_head>Step</.table_head>
                <.table_head class="text-center whitespace-nowrap">Waits for</.table_head>
                <.table_head class="whitespace-nowrap">Pull requests</.table_head>
                <.table_head class="whitespace-nowrap">Not merged</.table_head>
                <.table_head>Agent</.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row
                :for={ticket <- @tickets}
                id={"ticket-#{slug(ticket.repository)}-#{ticket.number}"}
              >
                <.table_cell>
                  <p :if={@many?}><.repository_name repository={ticket.repository} /></p>
                  <.link
                    navigate={ticket_path(ticket, @here)}
                    class="font-medium underline-offset-4 hover:underline"
                  >
                    {number(ticket.number)} {ticket.title}
                  </.link>
                  <.plan_line ticket={ticket} />
                  <div class="max-w-md">
                    <.question_line asking={Koba.Work.of(@work.asking, ticket)} />
                  </div>
                </.table_cell>
                <.table_cell>
                  <.state_badge finding={ticket.finding} board_status={ticket.board_status} />
                </.table_cell>
                <.table_cell><.step step={Koba.Work.step(@work.active, ticket)} /></.table_cell>
                <.table_cell>
                  <.wait_label wait={ticket.finding.waiting_for} detail={missing(ticket.finding)} />
                </.table_cell>
                <.table_cell data-column="pulls">
                  <.pulls pulls={ticket.pulls} place={ticket.place} repository={ticket.repository} />
                </.table_cell>
                <.table_cell data-column="local">
                  <.local_work work={ticket.work} />
                </.table_cell>
                <.table_cell data-column="agent">
                  <.work_button ticket={ticket} work={@work} />
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
          <p :if={@count > length(@tickets)} id="more-tickets" class="pt-4 text-sm">
            The first {length(@tickets)} in this order are here.
            <.link
              patch={choice_path(~p"/tickets", @choice, @only, all: true)}
              class="underline underline-offset-4"
            >
              Show all {@count}
            </.link>
          </p>
        </.card_content>
      </.card>

      <.unplaced_card :if={@unplaced && @unplaced.count > 0} report={@unplaced} />

      <.card id="done">
        <.card_header>
          <.card_title class="text-lg">
            Done, still on this computer ({length(@done.tickets)})
          </.card_title>
          <.card_description>
            {plural(length(@done.tickets), "closed ticket")} left worktrees or branches here: {size(
              @done.kb
            )}, of which {size(@done.safe_kb)} is safe to clean. Koba removes nothing. Last read: {read_time(
              @done.read_at
            )}
          </.card_description>
        </.card_header>
        <.card_content class="overflow-x-auto">
          <.table class="[&_th]:px-3 [&_td]:px-3">
            <.table_header>
              <.table_row>
                <.table_head>Ticket</.table_head>
                <.table_head>On this computer</.table_head>
                <.table_head class="text-right">Size</.table_head>
                <.table_head>Clean up</.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row
                :for={ticket <- @done.tickets}
                id={"done-#{slug(ticket.repository)}-#{ticket.number}"}
              >
                <.table_cell>
                  <p :if={@many?}><.repository_name repository={ticket.repository} /></p>
                  <a href={ticket.url} class="font-medium underline-offset-4 hover:underline">
                    {number(ticket.number)} {ticket.title}
                  </a>
                  <p class="text-xs text-muted-foreground">Closed {ticket.closed_on}</p>
                </.table_cell>
                <.leftovers group={ticket} />
              </.table_row>
              <.table_row :for={other <- @done.other} id={"done-other-" <> slug(other.repository)}>
                <.table_cell>
                  <p :if={@many?}><.repository_name repository={other.repository} /></p>
                  <p class="font-medium">No ticket number in the name</p>
                </.table_cell>
                <.leftovers group={other} />
              </.table_row>
            </.table_body>
          </.table>
        </.card_content>
      </.card>

      <.card :if={@done.shared != []} id="shared">
        <.card_header>
          <.card_title class="text-lg">Shared by all worktrees</.card_title>
          <.card_description>
            More than one worktree or project can use these, so they do not go with a ticket.
            A Docker volume with a ticket number belongs to that ticket.
          </.card_description>
        </.card_header>
        <.card_content>
          <ul class="divide-y text-sm">
            <li :for={item <- @done.shared} class="flex items-center gap-3 py-2">
              <.lucide name="lucide-database" />
              <span class="font-medium">{item["name"]}</span>
              <span class="min-w-0 flex-1 truncate font-mono text-xs text-muted-foreground">
                {item["path"]}
              </span>
              <span class="tabular-nums">{size(item["kb"])}</span>
            </li>
          </ul>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end

  attr :report, :map, required: true

  defp unplaced_card(assigns) do
    assigns = assign(assigns, limit: @unplaced)

    ~H"""
    <.card id="unplaced">
      <.card_header>
        <.card_title class="text-lg">Tickets with no repository ({@report.count})</.card_title>
        <.card_description>
          These tickets are open in Linear, but Koba cannot say which repository has them. No other
          list has them.
          <span :if={@report.in_cycle > 0}>{@report.in_cycle} of them in the current cycle.</span>
          Last read: {read_time(@report.read_at)}
        </.card_description>
      </.card_header>
      <.card_content>
        <ul class="divide-y">
          <li
            :for={group <- @report.groups}
            data-project={(group.project && group.project["id"]) || "none"}
            class="space-y-2 py-4 text-sm first:pt-0 last:pb-0"
          >
            <p :if={group.project}>
              <span class="font-medium">{group.project["name"]} ({length(group.tickets)}):</span>
              this project is not in koba.json. Add this text to <code>linear_projects</code>
              of its repository:
            </p>
            <pre
              :if={group.text}
              class="overflow-x-auto rounded-md bg-muted p-3 text-xs select-all"
              phx-no-format
            >{group.text}</pre>
            <p :if={!group.project}>
              <span class="font-medium">No project ({length(group.tickets)}):</span>
              these tickets have no project in Linear. Give each one a project, or name a branch with
              its number.
            </p>
            <details>
              <summary class="cursor-pointer">{plural(length(group.tickets), "ticket")}</summary>
              <ul class="mt-2 space-y-1">
                <li :for={ticket <- Enum.take(group.tickets, @limit)}>
                  <a href={ticket.url} class="underline-offset-4 hover:underline">
                    {ticket.number} {ticket.title}
                  </a>
                </li>
                <li :if={length(group.tickets) > @limit} class="text-muted-foreground">
                  and {length(group.tickets) - @limit} more
                </li>
              </ul>
            </details>
          </li>
        </ul>
      </.card_content>
    </.card>
    """
  end

  attr :group, :map, required: true

  defp leftovers(assigns) do
    {verdict, reasons} = assigns.group.verdict
    folders = Enum.count(assigns.group.items, & &1["folder"])

    assigns =
      assign(assigns,
        verdict: verdict,
        reasons: reasons,
        folders: folders,
        branches: length(assigns.group.items) - folders
      )

    ~H"""
    <.table_cell class="text-xs">
      <details>
        <summary class="cursor-pointer whitespace-nowrap">
          {[
            @folders > 0 && plural(@folders, "worktree"),
            @branches > 0 && plural(@branches, "branch", "branches")
          ]
          |> Enum.filter(& &1)
          |> Enum.join(", ")}
        </summary>
        <ul class="mt-2 space-y-2">
          <li :for={item <- @group.items}>
            <p class="font-mono break-all">{item["folder"] || item["branch"]}</p>
            <p class="text-muted-foreground">
              {[size(item["kb"]) | item_text(item)] |> Enum.join(", ")}
            </p>
          </li>
        </ul>
      </details>
    </.table_cell>
    <.table_cell class="text-right text-xs whitespace-nowrap tabular-nums">
      <p class="text-sm">{size(@group.kb)}</p>
      <p class="text-muted-foreground">{size(@group.build_kb)} build</p>
    </.table_cell>
    <.table_cell class="space-y-1 text-xs">
      <.badge
        variant="outline"
        data-verdict={@verdict}
        class={"gap-1 whitespace-nowrap " <> verdict_color(@verdict)}
      >
        <.lucide name={verdict_icon(@verdict)} /> {verdict_text(@verdict)}
      </.badge>
      <p :for={reason <- @reasons} class="text-muted-foreground">{reason}</p>
    </.table_cell>
    """
  end

  defp item_text(item) do
    case Cleanup.verdict([item]) do
      {:safe, []} -> ["safe to clean"]
      {_, reasons} -> reasons
    end
  end

  defp chip(true), do: "default"
  defp chip(false), do: "outline"

  defp verdict_text(:safe), do: "safe to clean"
  defp verdict_text(:check), do: "check first"
  defp verdict_text(:in_use), do: "in use"

  defp verdict_icon(:safe), do: "lucide-check"
  defp verdict_icon(:check), do: "lucide-triangle-exclamation-point"
  defp verdict_icon(:in_use), do: "lucide-play"

  defp verdict_color(:safe),
    do:
      "border-transparent bg-emerald-100 text-emerald-800 dark:bg-emerald-950 dark:text-emerald-300"

  defp verdict_color(:check),
    do: "border-transparent bg-amber-100 text-amber-900 dark:bg-amber-950 dark:text-amber-300"

  defp verdict_color(:in_use),
    do: "border-transparent bg-sky-100 text-sky-900 dark:bg-sky-950 dark:text-sky-300"

  defp size(nil), do: "size not known"
  defp size(kb) when kb >= 1_048_576, do: "#{Float.round(kb / 1_048_576, 1)} GB"
  defp size(kb), do: "#{round(kb / 1024)} MB"
end
