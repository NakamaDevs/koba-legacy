defmodule KobaWeb.TicketsLive do
  use KobaWeb, :live_view

  alias Koba.{Board, Cleanup, Observer, Pulls, Tasks, Trackers, Unplaced, Workspace}
  alias Koba.Cleanup.Remover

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

    {:ok,
     socket
     |> assign(page_title: "Tickets", rest_timer: nil, cleanup: nil, cleanup_report: nil)
     # The filter for one computer (#111). The address has the selection. No selection shows all computers.
     |> assign(computer: nil, computers: Koba.Work.Computer.names())
     |> rest()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    only = params |> Map.get("repos", "") |> String.split(",", trim: true) |> Enum.uniq()

    {:noreply,
     socket
     |> assign(only: only, all?: params["all"] == "true", choice: choice(params))
     |> KobaWeb.ComputerFilter.select(params)
     |> load()}
  end

  @impl true
  def handle_event("computer", params, socket),
    do: {:noreply, KobaWeb.ComputerFilter.patch(socket, ~p"/tickets", params)}

  def handle_event("read_now", _params, socket) do
    socket =
      case "read-tickets" |> Tasks.find() |> Tasks.start() do
        {:error, message} -> put_flash(socket, :error, message)
        {:ok, _} -> clear_flash(socket)
      end

    {:noreply, rest(socket)}
  end

  # A server starts no program and changes nothing there. See `docs/specs/k36-sign-in-to-the-server.md`.
  def handle_event(event, _params, %{assigns: %{work: %{server?: true}}} = socket)
      when event in ["cleanup-preview", "cleanup-remove"],
      do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  # The first press reads the items again and shows what can go. Nothing goes before the confirmation.
  def handle_event("cleanup-preview", %{"repository" => repository} = params, socket) do
    number = if params["number"] in [nil, ""], do: nil, else: params["number"]

    {:noreply,
     socket
     |> assign(
       cleanup: %{repository: repository, number: number, state: :reading},
       cleanup_report: nil
     )
     |> start_async(:cleanup_preview, fn -> Remover.preview(repository, number) end)}
  end

  def handle_event("cleanup-cancel", _params, socket),
    do: {:noreply, assign(socket, cleanup: nil)}

  def handle_event(
        "cleanup-remove",
        params,
        %{assigns: %{cleanup: %{plan: plan, state: :ready}}} = socket
      ) do
    mode = if params["mode"] == "build", do: :build, else: :all

    names =
      for entry <- plan.entries,
          Remover.can?(entry, mode),
          entry.name in List.wrap(params["items"]),
          do: entry.name

    if names == [] do
      {:noreply, put_flash(socket, :error, "Select at least one item that can go in this way.")}
    else
      {:noreply,
       socket
       |> clear_flash()
       |> assign(cleanup: Map.put(socket.assigns.cleanup, :state, :removing))
       |> start_async(:cleanup_remove, fn -> Remover.remove(plan, names, mode) end)}
    end
  end

  def handle_event("cleanup-remove", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:cleanup_preview, {:ok, result}, %{assigns: %{cleanup: %{}}} = socket) do
    cleanup =
      case result do
        {:ok, plan} -> Map.merge(socket.assigns.cleanup, %{state: :ready, plan: plan})
        {:error, text} -> Map.merge(socket.assigns.cleanup, %{state: :error, error: text})
      end

    {:noreply, assign(socket, cleanup: cleanup)}
  end

  def handle_async(:cleanup_remove, {:ok, {:ok, report}}, socket),
    do: {:noreply, socket |> assign(cleanup: nil, cleanup_report: report) |> load()}

  def handle_async(:cleanup_remove, {:ok, {:error, text}}, %{assigns: %{cleanup: %{}}} = socket) do
    cleanup = Map.merge(socket.assigns.cleanup, %{state: :error, error: text})
    {:noreply, assign(socket, cleanup: cleanup)}
  end

  # The owner closed the confirmation, or the work ended with an exception.
  def handle_async(name, result, socket) when name in [:cleanup_preview, :cleanup_remove] do
    socket =
      case result do
        {:exit, _reason} ->
          socket
          |> assign(cleanup: nil)
          |> put_flash(
            :error,
            "The clean-up ended with an error. Read the result of the next read of the disk before you try again."
          )

        _ ->
          socket
      end

    {:noreply, socket}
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
      # The computer of the newest run of each ticket (#111).
      ticket_computers: Koba.Work.Computer.of_tickets(),
      closed: Cleanup.open_pulls(only, board.tickets),
      # They belong to no repository, so a selection never has them.
      unplaced: if(only == [], do: Unplaced.report(board.tickets)),
      failures: Enum.filter(Observer.failures(), &Board.selected?(&1.repository, only)),
      config_error: report.config_error,
      key_missing?: Trackers.key_missing?(report.config),
      no_trusted_list:
        Koba.Trusted.without_list(
          report.config,
          for(%{name: name} <- board.repositories, do: name)
        )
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
    unfiltered = length(shown)

    # The run that works now is newer than the last read of the list.
    computer = fn ticket ->
      case Koba.Work.of(assigns.work.active, ticket) do
        nil -> Koba.Work.Computer.of(assigns.ticket_computers, ticket)
        run -> Koba.Work.Computer.name(run)
      end
    end

    shown =
      if assigns.computer,
        do: Enum.filter(shown, &(computer.(&1) == assigns.computer)),
        else: shown

    tickets = if assigns.all?, do: shown, else: Enum.take(shown, @limit)
    tickets = Enum.map(tickets, &Map.put(&1, :computer, computer.(&1)))

    assigns =
      assign(assigns,
        board: board,
        waiting: waiting,
        count: length(shown),
        unfiltered: unfiltered,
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

      <KobaWeb.GroupComponents.picker page={~p"/tickets"} selected={@only} />

      <KobaWeb.ComputerFilter.computer_filter names={@computers} selected={@computer} />

      <.cycle_filter
        page={~p"/tickets"}
        choice={@choice}
        repositories={@only}
        tickets={@board.tickets}
      />

      <.config_notice error={@config_error} />

      <.no_linear_key missing?={@key_missing?} />
      <.no_trusted_list organizations={@no_trusted_list} />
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
            {if @unfiltered == length(@board.tickets),
              do: "All open tickets",
              else: "Tickets of the current cycle"}{if @computer, do: " with work on #{@computer}"} ({@count})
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
                  <p :if={ticket.computer}>
                    <KobaWeb.ComputerFilter.computer_name name={ticket.computer} />
                  </p>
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

      <.cleanup_report :if={@cleanup_report} report={@cleanup_report} />
      <.cleanup_confirm :if={@cleanup} cleanup={@cleanup} />

      <.card id="done">
        <.card_header>
          <.card_title class="text-lg">
            Done, still on this computer ({length(@done.tickets)})
          </.card_title>
          <.card_description>
            {plural(length(@done.tickets), "closed ticket")} left worktrees or branches here: {size(
              @done.kb
            )}, of which {size(@done.safe_kb)} is safe to clean. Koba removes an item only after you confirm it by its name. Last read: {read_time(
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
                <.leftovers group={ticket} busy?={@cleanup != nil} server?={@work.server?} />
              </.table_row>
              <.table_row :for={other <- @done.other} id={"done-other-" <> slug(other.repository)}>
                <.table_cell>
                  <p :if={@many?}><.repository_name repository={other.repository} /></p>
                  <p class="font-medium">No ticket number in the name</p>
                </.table_cell>
                <.leftovers group={other} busy?={@cleanup != nil} server?={@work.server?} />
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
  attr :busy?, :boolean, default: false
  attr :server?, :boolean, default: false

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
      <.button
        :if={!@server?}
        type="button"
        size="sm"
        variant="outline"
        class="gap-1.5"
        data-cleanup-open
        phx-click="cleanup-preview"
        phx-value-repository={@group.repository}
        phx-value-number={@group[:number]}
        disabled={@busy?}
      >
        <.lucide name="lucide-trash" /> Clean up…
      </.button>
    </.table_cell>
    """
  end

  attr :cleanup, :map, required: true

  # The confirmation names each item, what goes with it, and each ignored file that nothing can make again.
  defp cleanup_confirm(assigns) do
    entries = if assigns.cleanup[:plan], do: assigns.cleanup.plan.entries, else: []

    assigns =
      assign(assigns,
        entries: entries,
        all?: Enum.any?(entries, &Remover.can?(&1, :all)),
        build?: Enum.any?(entries, &Remover.can?(&1, :build)),
        form: to_form(%{}, as: :cleanup)
      )

    ~H"""
    <.card id="cleanup-confirm" class="border-2 border-amber-500 dark:border-amber-500/70">
      <.card_header>
        <.card_title class="text-lg">
          Remove from this computer: {@cleanup.repository} {if @cleanup.number,
            do: number(@cleanup.number),
            else: "(no ticket number in the name)"}
        </.card_title>
        <.card_description>
          Koba removes only the items that you select here. It checks each one again directly before it
          removes it, and it keeps an item that changed. A removed worktree does not come back. A removed
          branch comes back with its commit while Git has it.
        </.card_description>
      </.card_header>
      <.card_content class="space-y-3 text-sm">
        <p :if={@cleanup.state == :reading} id="cleanup-reading" role="status">
          Koba reads the remote and these items again…
        </p>
        <p :if={@cleanup.state == :removing} id="cleanup-removing" role="status">
          Koba removes the selected items…
        </p>
        <p
          :if={@cleanup.state == :error}
          id="cleanup-error"
          role="alert"
          class="font-medium text-red-700 dark:text-red-400"
        >
          {@cleanup.error}
        </p>
        <.form
          :if={@cleanup.state == :ready}
          for={@form}
          id="cleanup-form"
          phx-submit="cleanup-remove"
          class="space-y-3"
        >
          <ul class="divide-y">
            <li
              :for={{entry, index} <- Enum.with_index(@entries)}
              id={"cleanup-item-#{index}"}
              data-cleanup-can={entry.can}
              class="space-y-1 py-3 first:pt-0"
            >
              <label class="flex items-start gap-2">
                <input
                  type="checkbox"
                  id={"cleanup-select-#{index}"}
                  name="items[]"
                  value={entry.name}
                  checked={entry.can == :all}
                  disabled={entry.can == :nothing}
                  class="mt-1"
                />
                <span class="min-w-0 space-y-1">
                  <span class="block font-mono text-xs break-all">{entry.name}</span>
                  <span :if={entry.can == :all} class="block">
                    Can go: {Enum.join(Remover.parts(entry), " and ")} ({size(entry.kb)}). The remote
                    has its commits.
                  </span>
                  <span :if={entry.can == :build} class="block">
                    Only the build output can go ({size(entry.build_kb)}): {Enum.join(
                      entry.build_names,
                      ", "
                    )}
                  </span>
                  <span :if={entry.can == :nothing} class="block">Stays.</span>
                  <span
                    :if={entry.reasons != []}
                    class="block text-amber-800 dark:text-amber-300"
                  >
                    The worktree and the branch stay, because: {Enum.join(entry.reasons, ", ")}.
                  </span>
                  <span :if={entry.can == :all and entry.ignored != []} class="block">
                    <span class="font-medium text-amber-800 dark:text-amber-300">
                      These ignored files are not build output. They go with the worktree, and nothing
                      makes them again:
                    </span>
                    <span class="block font-mono text-xs break-all">
                      {Enum.join(Enum.take(entry.ignored, 40), ", ")}
                      <span :if={length(entry.ignored) > 40}>
                        and {length(entry.ignored) - 40} more
                      </span>
                    </span>
                  </span>
                  <span
                    :if={entry.can == :all and entry.folder != nil and entry.ignored == []}
                    class="block text-muted-foreground"
                  >
                    It has no ignored file that is not build output.
                  </span>
                </span>
              </label>
            </li>
          </ul>
          <div class="flex flex-wrap gap-2">
            <.button
              :if={@all?}
              type="submit"
              id="cleanup-remove-all"
              name="mode"
              value="all"
              variant="destructive"
              size="sm"
            >
              Remove the selected worktrees and branches
            </.button>
            <.button
              :if={@build?}
              type="submit"
              id="cleanup-remove-build"
              name="mode"
              value="build"
              variant="outline"
              size="sm"
            >
              Remove only the build output of the selected items
            </.button>
            <.button
              type="button"
              id="cleanup-cancel"
              variant="ghost"
              size="sm"
              phx-click="cleanup-cancel"
            >
              Cancel
            </.button>
          </div>
          <p :if={!@all? and !@build?} id="cleanup-nothing">Nothing of this ticket can go now.</p>
        </.form>
        <.button
          :if={@cleanup.state == :error}
          type="button"
          variant="outline"
          size="sm"
          phx-click="cleanup-cancel"
        >
          Close
        </.button>
      </.card_content>
    </.card>
    """
  end

  attr :report, :map, required: true

  defp cleanup_report(assigns) do
    ~H"""
    <.card id="cleanup-report">
      <.card_header>
        <.card_title class="text-lg">
          Result of the clean-up: {@report.repository} {@report.number && number(@report.number)}
        </.card_title>
        <.card_description>
          {size(@report.freed_kb)} is free again. {read_time(@report.at)}. The sizes below are new after
          the next read of the disk.
        </.card_description>
      </.card_header>
      <.card_content>
        <ul class="divide-y text-sm">
          <li :for={line <- @report.lines} data-cleanup-result={line.name} class="space-y-1 py-2">
            <p class="font-mono text-xs break-all">{line.name}</p>
            <p :for={done <- line.done} class="flex items-start gap-1.5">
              <.lucide name="lucide-check" class="mt-0.5 shrink-0" />
              <span class="break-all">Koba {done}.</span>
            </p>
            <p :if={line.kept} class="flex items-start gap-1.5 text-amber-800 dark:text-amber-300">
              <.lucide name="lucide-triangle-exclamation-point" class="mt-0.5 shrink-0" />
              <span class="break-all">It stays, because {line.kept}.</span>
            </p>
          </li>
        </ul>
      </.card_content>
    </.card>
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
