defmodule KobaWeb.HomeLive do
  @moduledoc "What is pressing in all repositories."
  use KobaWeb, :live_view

  alias Koba.{Board, Cleanup, Delivery, Observer, Pulls, Trackers, Unplaced, Work, Workspace}
  alias KobaWeb.{Timeline, WorkHook}

  @batch 25

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Observer.subscribe()
      Workspace.subscribe()
      Pulls.subscribe()
      Cleanup.subscribe()
      Koba.Analytics.Collector.subscribe()
    end

    {:ok,
     socket
     |> assign(
       timing: Koba.Analytics.Collector.snapshot(),
       # The end of the visit before this one. Only a real page saves a visit, not its first HTML.
       since: if(connected?(socket), do: Delivery.Visit.open()),
       change_limit: 6,
       page_title: "Work",
       draft_limit: 3,
       row_limit: @batch,
       filters: %{},
       tools: nil,
       ticket: nil
     )
     |> stream_configure(:recent, dom_id: &("recent-" <> &1.attempt))
     |> stream_configure(:drafts,
       dom_id: &("draft-" <> Base.url_encode64(&1.url, padding: false))
     )
     |> stream_configure(:issues,
       dom_id: &("work-" <> Base.url_encode64(&1.item, padding: false))
     )
     |> load()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = Delivery.filters(params)
    selection = choice(params)

    changed? =
      Map.delete(filters, "item") != Map.delete(socket.assigns.filters, "item") or
        selection != socket.assigns[:choice]

    {:noreply,
     socket
     |> assign(
       filters: filters,
       # The disclosure stays open while the owner changes filters. A ticket closes it.
       tools: if(filters["item"] == socket.assigns.filters["item"], do: socket.assigns.tools),
       choice: selection,
       row_limit: if(changed?, do: @batch, else: socket.assigns.row_limit),
       evidence_params:
         params |> Map.take(~w(evidence run attempt)) |> Map.filter(&is_binary(elem(&1, 1)))
     )
     |> refresh_work()}
  end

  @impl true
  def handle_info(:analytics_updated, socket),
    do: {:noreply, assign(socket, timing: Koba.Analytics.Collector.snapshot())}

  def handle_info(event, socket)
      when event in [:observed, :workspace_observed, :pulls_observed, :cleanup_observed],
      do: {:noreply, socket |> load() |> refresh_work()}

  @impl true
  def handle_event("toggle-work-panel", %{"panel" => "filters"}, socket) do
    {:noreply, assign(socket, tools: if(socket.assigns.tools != "filters", do: "filters"))}
  end

  def handle_event("more-changes", _params, socket),
    do: {:noreply, update(socket, :change_limit, &(&1 + 20))}

  def handle_event("more", _params, socket),
    do: {:noreply, socket |> update(:draft_limit, &(&1 + 12)) |> draft_list()}

  def handle_event("more-work", _, socket),
    do: {:noreply, socket |> update(:row_limit, &(&1 + @batch)) |> refresh_work()}

  def handle_event("search-work", %{"find" => form}, socket) when is_map(form) do
    previous = socket.assigns.filters

    changed =
      previous
      |> Map.drop(~w(repo q))
      |> Map.merge(Map.take(form, ~w(repo q)))
      |> Delivery.filters()

    # Another repository closes the ticket. A wider scope still has it.
    filters =
      if changed["repo"] in [nil, previous["repo"], ticket_repository(previous)],
        do: Map.merge(changed, socket.assigns.evidence_params),
        else: Map.delete(changed, "item")

    {:noreply, push_patch(socket, to: work_path(socket.assigns.choice, filters), replace: true)}
  end

  defp ticket_repository(filters) do
    with {repository, _number} <- Delivery.parse_item(filters["item"]), do: repository
  end

  defp more(filters) do
    filters |> Enum.reject(&(&1 == {"view", "focus"})) |> Enum.sort()
  end

  defp work_path(choice, filters), do: choice_path("/", choice, [], more(filters))

  # What makes the list shorter, each with the address that removes only this filter.
  defp applied(choice, filters, retained, views) do
    view = Enum.find(views, fn {key, _, _} -> key == filters["view"] end)

    [
      choice.show == :current &&
        {"cycle", "Current cycle", work_path(%{choice | show: :all}, retained)},
      filters["view"] not in ~w(focus attention all) &&
        {"view", elem(view, 1), work_path(choice, Map.put(retained, "view", "all"))},
      choice.order == :date &&
        {"order", "Date first", work_path(%{choice | order: :priority}, retained)},
      filters["repo"] &&
        {"repo", filters["repo"], work_path(choice, Map.delete(retained, "repo"))},
      filters["q"] && {"q", "“#{filters["q"]}”", work_path(choice, Map.delete(retained, "q"))}
    ]
    |> Enum.filter(& &1)
  end

  # Search and Repository are always on the page. These are behind Filters.
  defp inside(applied), do: Enum.count(applied, &(elem(&1, 0) in ~w(cycle view order)))

  defp old_read?(nil), do: false
  defp old_read?(at), do: DateTime.diff(DateTime.utc_now(), at, :hour) >= 24

  defp outside(:closed, _), do: "Saved ticket: it is no longer in the open tickets"
  defp outside(:done, _), do: "Not in the list: it is done"
  defp outside(:cycle, _), do: "Not in the list: it is outside the current cycle"
  defp outside(:search, _), do: "Not in the list: it does not match the search"

  defp outside(:view, page) do
    {_, label, _} = Enum.find(page.views, fn {key, _, _} -> key == page.filters["view"] end)
    "Not in the list: it does not match #{label}"
  end

  @doc "Update the stream when an agent changes. Keep the selected ticket in the same scope."
  def refresh_work(socket, read_steps \\ false) do
    %{report: report, work: work, choice: choice, filters: filters} = socket.assigns
    board = report |> Board.scope(filters["repo"]) |> Board.with_agents(work)
    latest = if read_steps, do: Delivery.last_steps(report.names), else: socket.assigns.latest
    page = Delivery.work(board.tickets, work.asking, choice, filters, Date.utc_today(), latest)
    index = Enum.find_index(page.rows, &(&1.item == filters["item"]))
    limit = max(socket.assigns.row_limit, (index || 0) + 1)
    list = Map.delete(filters, "item")
    form = to_form(%{"q" => filters["q"] || "", "repo" => filters["repo"] || ""}, as: :find)
    scope = board.tickets
    recent = Delivery.recent(latest, filters)

    retained =
      if(page.selected, do: Map.merge(filters, socket.assigns.evidence_params), else: list)

    socket
    |> assign(
      latest: latest,
      recent_count: length(recent),
      featured: if(!page.selected, do: Timeline.feature(work, recent)),
      page: Map.drop(page, [:rows, :selected]),
      form: form,
      list: list,
      list_path: work_path(choice, list),
      row_limit: limit,
      retained: retained,
      here: work_path(choice, retained),
      applied: applied(choice, filters, retained, page.views),
      cycle_tickets: scope,
      cycle_summary: Delivery.cycle(scope)
    )
    |> draft_list()
    |> stream(:recent, recent, reset: true)
    |> stream(:issues, Enum.take(page.rows, limit), reset: true)
    |> select(page.selected)
  end

  defp select(socket, nil) do
    assign(socket,
      ticket: nil,
      evidence_scope: nil,
      timeline: nil,
      runs: [],
      story: nil,
      asking: nil,
      owner_test?: false,
      page_title: "Work"
    )
  end

  defp select(socket, %{ticket: ticket} = row) do
    %{choice: choice, filters: filters, evidence_params: params, work: work} = socket.assigns
    same? = socket.assigns.ticket && Delivery.item(socket.assigns.ticket) == Delivery.item(ticket)

    socket =
      assign(socket,
        ticket: ticket,
        selected_row: row,
        asking: Work.of(work.asking, ticket),
        owner_test?:
          owner_test?(ticket, Work.of(work.asking, ticket), Work.of(work.active, ticket)),
        page_title: "#{number(ticket.number)} · Work"
      )

    socket =
      if same?,
        do: socket,
        else:
          socket
          |> assign(evidence_scope: nil)
          |> WorkHook.load_runs(ticket)
          |> WorkHook.show_question()

    Timeline.load(socket, params, work_path(choice, filters))
  end

  defp draft_list(socket) do
    drafts = Delivery.draft_scope(socket.assigns.report.drafts, socket.assigns.filters["repo"])
    stream(socket, :drafts, Enum.take(drafts.items, socket.assigns.draft_limit), reset: true)
  end

  defp load(socket) do
    board = Board.home_report()
    workspace = Workspace.report()
    if connected?(socket), do: Delivery.Visit.still_open()

    assign(socket,
      changes: Delivery.Visit.changes(board.names, socket.assigns.since),
      report: board,
      latest: Delivery.last_steps(board.names),
      unplaced: Unplaced.report(board.tickets),
      failures: Observer.failures(),
      people: Koba.People.home(),
      key_missing?: Trackers.key_missing?(workspace.config),
      closed: Cleanup.open_pulls([], board.tickets),
      config_error: workspace.config_error
    )
  end

  attr :row, :map, required: true

  defp work_status(assigns) do
    ~H"""
    <.badge :if={@row.stopped} variant="outline" data-work-status="stopped">Stopped</.badge>
    <.badge
      :if={@row.failed}
      data-work-status="failed"
      variant="outline"
      class="text-rose-700 dark:text-rose-300"
    >
      Needs repair
    </.badge>
    <.state_badge
      :if={!@row.failed and !@row.stopped}
      finding={@row.ticket.finding}
      board_status={@row.ticket.board_status}
    />
    """
  end

  defp counts_text(rows) do
    counts = Enum.frequencies_by(rows, & &1.kind)

    [:done, :verified, :repair]
    |> Enum.filter(&counts[&1])
    |> Enum.map_join(" · ", &"#{plural(counts[&1], "ticket")} #{change_words(&1)}")
  end

  defp change_words(:done), do: "done"
  defp change_words(:verified), do: "with a verified step"
  defp change_words(:repair), do: "in repair by Koba"

  defp change_icon(:repair), do: "lucide-wrench"
  defp change_icon(:done), do: "lucide-circle-check-big"
  defp change_icon(:verified), do: "lucide-check"

  defp change_color(:repair), do: "text-amber-800 dark:text-amber-300"
  defp change_color(_kind), do: "text-emerald-700 dark:text-emerald-400"

  defp days_away(since) do
    hours = DateTime.diff(DateTime.utc_now(), since, :hour)
    if hours >= 48, do: "#{div(hours, 24)} days ago", else: "#{hours} hours ago"
  end

  defp owner(:me), do: "Assigned to you"
  defp owner(:other), do: "Assigned to another person"
  defp owner(:nobody), do: "Unassigned"
  defp owner(_), do: "Owner unknown"

  @impl true
  def render(assigns) do
    # Not with the name of the saved value: LiveView would compare it with that one, and not with the
    # last one on the page.
    board =
      assigns.report |> Board.scope(assigns.filters["repo"]) |> Board.with_agents(assigns.work)

    failures = Delivery.scoped(assigns.failures, assigns.filters["repo"])

    assigns =
      assigns
      |> assign([board: board] ++ Map.to_list(Board.home(board, assigns.choice)))
      |> assign(scope_failures: failures)
      |> assign(since_rows: Delivery.scoped(assigns.changes.rows, assigns.filters["repo"]))

    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div class={[
        "flex-wrap items-center justify-between gap-2",
        if(@ticket, do: "hidden lg:flex", else: "flex")
      ]}>
        <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
          <h1 class={
            if @recent_count > 0, do: "sr-only", else: "text-2xl font-semibold tracking-tight"
          }>
            Work
          </h1>
          <span class="text-xs text-muted-foreground" id="last-good-read">
            Last read {read_time(@board.read_at)}
          </span>
        </div>
      </div>

      <.config_notice error={@config_error} />
      <.no_linear_key missing?={@key_missing?} />
      <.no_answer :if={@board.read_at} failures={@scope_failures} />
      <KobaWeb.PeopleComponents.people_home people={@people} />
      <p
        :if={old_read?(@board.read_at)}
        id="work-read-old"
        role="status"
        class="text-sm font-medium text-amber-800 dark:text-amber-300"
      >
        The oldest read of these tickets is at least a day old: {read_time(@board.read_at)}. Tickets can be different now.
      </p>

      <section
        :if={@since && !@ticket}
        id="since-last-visit"
        aria-labelledby="since-title"
        class="min-w-0 space-y-2 border-b pb-3"
      >
        <div class="flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1">
          <h2 id="since-title" class="text-lg font-semibold tracking-tight">
            Since your last visit
          </h2>
          <p id="since-mark" class="text-xs text-muted-foreground">
            since <time datetime={DateTime.to_iso8601(@since)}>{local_time(@since)}</time>
            <span :if={old_read?(@since)}> · {days_away(@since)}</span>
          </p>
        </div>
        <p :if={@since_rows == []} id="since-nothing" class="text-sm text-muted-foreground">
          No step ended since then. Koba needs no visit to go on with the work.
        </p>
        <p :if={@since_rows != []} id="since-counts" class="text-sm text-muted-foreground">
          {counts_text(@since_rows)}
        </p>
        <ul :if={@since_rows != []} id="since-changes" class="divide-y">
          <li :for={change <- Enum.take(@since_rows, @change_limit)} id={"since-" <> change.attempt}>
            <.link
              data-change-kind={change.kind}
              patch={work_path(@choice, Map.put(@list, "item", change.item)) <> "#selected-ticket"}
              class="grid min-w-0 grid-cols-[auto_minmax(0,1fr)] items-start gap-x-2 py-2 [overflow-wrap:anywhere] hover:bg-muted/60 focus-visible:outline-ring"
            >
              <.lucide
                name={change_icon(change.kind)}
                class={"mt-0.5 size-4 " <> change_color(change.kind)}
              />
              <span class="min-w-0">
                <span class="block text-xs text-muted-foreground">
                  <span class={"font-medium " <> change_color(change.kind)}>{Delivery.Visit.text(
                    change.kind
                  )}</span>
                  · {change.repository} {number(change.number)} · Step {change.step} · {local_time(
                    change.finished_at
                  )}
                </span>
                <span class="line-clamp-2 text-sm font-medium">{change.summary || change.title}</span>
              </span>
            </.link>
          </li>
        </ul>
        <.button
          :if={length(@since_rows) > @change_limit}
          type="button"
          variant="ghost"
          class="h-11 w-full"
          id="since-more"
          phx-click="more-changes"
        >
          Show more · {length(@since_rows) - @change_limit} left
        </.button>
      </section>

      <.card
        id="recent-results"
        class={"min-w-0 gap-0 rounded-none border-0 border-b bg-transparent pt-0 pb-4 shadow-none " <> if(@recent_count == 0 || @ticket, do: "hidden", else: "")}
      >
        <ul
          id="recent-work"
          phx-update="stream"
          class="grid min-w-0 gap-x-10 lg:grid-cols-[minmax(0,1.3fr)_minmax(20rem,1fr)]"
        >
          <li
            :for={{id, result} <- @streams.recent}
            id={id}
            class="group min-w-0 border-b last:border-0 first:row-span-3 first:border-0"
          >
            <.link
              data-result-ticket={result.item}
              patch={work_path(@choice, Map.put(@list, "item", result.item)) <> "#selected-ticket"}
              class="block min-w-0 py-2 [overflow-wrap:anywhere] hover:underline"
            >
              <span class="block text-xs text-muted-foreground">{result.repository} {number(
                result.number
              )} · Step {result.step} · {words(result.state)}</span>
              <span class="line-clamp-2 text-sm font-medium group-first:mt-2 group-first:text-3xl group-first:font-semibold group-first:tracking-tight lg:group-first:text-4xl">{result.summary}</span>
              <span class="mt-1 hidden text-sm text-muted-foreground group-first:block">{result.title}</span>
              <span class={[
                button_variant(%{variant: "default", size: "sm"}),
                "mt-4 hidden! group-first:inline-flex!"
              ]}>Proof</span>
            </.link>
          </li>
        </ul>
        <Timeline.recording
          :if={@featured}
          root={@featured.root}
          clip={@featured.clip}
          ticket={@featured.ticket}
        />
      </.card>

      <section
        id="cycle-overview"
        aria-label="Work filters"
        class={["min-w-0 space-y-1.5", @ticket && "hidden lg:block"]}
      >
        <div class="flex min-w-0 items-center justify-between gap-1 border-b">
          <nav
            id="work-views"
            aria-label="Ticket list"
            class="flex min-w-0 items-center gap-1 sm:gap-3"
          >
            <.link
              :for={{key, label, count} <- @page.views}
              :if={key in ~w(focus attention all)}
              id={"view-#{key}"}
              patch={work_path(@choice, Map.put(@retained, "view", key))}
              aria-current={@filters["view"] == key && "true"}
              class={[
                "inline-flex h-11 items-center justify-center gap-1 border-b-2 px-1 text-sm font-medium transition-colors hover:text-foreground focus-visible:outline-ring sm:gap-2 sm:px-2",
                if(@filters["view"] == key,
                  do: "border-foreground text-foreground",
                  else: "border-transparent text-muted-foreground"
                )
              ]}
            >
              {label}
              <span class={[
                "text-xs tabular-nums",
                key == "attention" && count > 0 && "text-amber-800 dark:text-amber-300"
              ]}>
                <span class="sm:hidden">{if count > 99, do: "99+", else: count}</span>
                <span class="hidden sm:inline">{count}</span>
              </span>
            </.link>
          </nav>
          <button
            type="button"
            phx-click="toggle-work-panel"
            phx-value-panel="filters"
            id="work-tools-filters"
            aria-label={"Filters, #{inside(@applied)} on"}
            aria-controls="work-panel-filters"
            aria-expanded={to_string(@tools == "filters")}
            class={[
              "inline-flex h-11 min-w-11 shrink-0 items-center justify-center gap-1 rounded-md px-2 text-sm hover:bg-muted focus-visible:outline-ring",
              @tools == "filters" && "bg-muted"
            ]}
          >
            <.lucide name="lucide-settings-2" class="size-[1.125rem]" />
            <span class="hidden sm:inline">Filters</span>
            <span :if={inside(@applied) > 0} class="text-xs font-medium tabular-nums">{inside(
              @applied
            )}</span>
          </button>
        </div>
        <.form
          for={@form}
          id="work-filters"
          phx-change="search-work"
          phx-submit="search-work"
          class="min-w-0"
        >
          <div
            id="work-search"
            class="grid min-w-0 gap-2 py-1 sm:grid-cols-[minmax(0,1fr)_minmax(0,18rem)]"
          >
            <div class="relative min-w-0">
              <label for="work-query" class="sr-only">Search tickets</label>
              <.lucide
                name="lucide-search"
                class="pointer-events-none absolute top-3.5 left-3 size-4 text-muted-foreground"
              />
              <.input
                type="text"
                inputmode="search"
                field={@form[:q]}
                id="work-query"
                phx-debounce="180"
                maxlength="160"
                autocomplete="off"
                placeholder="Search tickets"
                class="h-11 w-full pl-9 text-base sm:text-sm"
              />
            </div>
            <div class="min-w-0">
              <label for="work-repo" class="sr-only">Repository</label>
              <select
                id="work-repo"
                name={@form[:repo].name}
                class="h-11 w-full min-w-0 truncate rounded-md border border-input bg-background px-3 text-base shadow-xs focus-visible:ring-2 focus-visible:ring-ring sm:text-sm"
              >
                <option value="" selected={@form[:repo].value == ""}>All repositories</option>
                <option
                  :if={
                    @filters["repo"] && @filters["repo"] not in @board.names &&
                      !Koba.Groups.of(String.split(@filters["repo"], ","))
                  }
                  value={@filters["repo"]}
                  selected
                >
                  {if @filters["repo"] =~ ",",
                    do: "Some repositories",
                    else: "Unavailable repository"}
                </option>
                <option
                  :for={group <- Koba.Groups.all()}
                  value={Koba.Groups.filter(group)}
                  selected={Koba.Groups.of(String.split(@form[:repo].value || "", ",")) == group}
                >
                  Group: {group.name}
                </option>
                <option :for={name <- @board.names} value={name} selected={name == @form[:repo].value}>
                  {name}
                </option>
              </select>
            </div>
          </div>
          <div
            id="work-panel-filters"
            class={[
              "w-full min-w-0 space-y-3 border-b pt-2 pb-3 text-sm [&_a]:min-h-11 [&_summary]:min-h-11 [&_summary]:py-3",
              @tools != "filters" && "hidden"
            ]}
          >
            <nav aria-label="More filters" class="flex flex-wrap items-center gap-1">
              <.link
                :for={{key, label, count} <- @page.views}
                :if={key not in ~w(focus attention all)}
                id={"view-#{key}"}
                patch={work_path(@choice, Map.put(@retained, "view", key))}
                aria-current={@filters["view"] == key && "true"}
                class={[
                  "flex min-h-11 items-center gap-2 rounded-md border px-2.5 hover:bg-muted",
                  @filters["view"] == key && "border-foreground bg-muted font-medium"
                ]}
              >
                {label} <span class="text-xs tabular-nums">{count}</span>
              </.link>
            </nav>
            <.cycle_filter
              page={~p"/"}
              choice={@choice}
              tickets={@cycle_tickets}
              more={more(@retained)}
            />
            <.link
              id="cycle-all"
              navigate={choice_path("/tickets", @choice, List.wrap(@filters["repo"]))}
              class="inline-flex min-h-11 items-center gap-1.5 font-medium hover:underline"
            >
              Ticket board <.lucide name="lucide-arrow-right" class="size-4" />
            </.link>
          </div>
        </.form>
        <div class="flex min-w-0 flex-wrap items-center justify-between gap-1 text-xs">
          <ul
            :if={@applied != []}
            id="applied-work-filters"
            aria-label="Filters on"
            class="flex min-w-0 flex-1 flex-wrap items-center gap-1"
          >
            <li :for={{key, label, path} <- @applied} class="max-w-full min-w-0">
              <.link
                id={"clear-#{key}"}
                patch={path}
                aria-label={"Remove filter: #{label}"}
                class="inline-flex min-h-11 max-w-full min-w-11 items-center gap-1 rounded-md bg-muted px-2 [overflow-wrap:anywhere] hover:bg-accent focus-visible:outline-ring"
              >
                <span class="min-w-0">{label}</span>
                <.lucide name="lucide-x" class="size-3.5 shrink-0" />
              </.link>
            </li>
          </ul>
          <.link
            :if={@applied != []}
            id="clear-work-filters"
            patch="/?cycle=all&view=all"
            class="inline-flex min-h-11 items-center gap-1 px-1 text-muted-foreground hover:text-foreground"
          >
            Clear all
          </.link>
        </div>
        <p class="sr-only" id="work-scope" role="status">
          <strong class="font-semibold text-foreground">{plural(@page.count, "ticket")}</strong>
          <span :if={@filters["view"] == "focus"}> · Urgent, high or due within seven days, including overdue work.</span>
          <span :if={@filters["view"] == "due"}> · Due within seven days, including overdue work. Dates use UTC.</span>
          <span :if={@filters["view"] == "decisions"}> · Only recorded decisions about the product, cost or public access.</span>
          <span :if={@filters["view"] == "attention"}> · A check, an agent or a dependency needs attention.</span>
          <span :if={@filters["view"] == "high"}> · Urgent or high priority.</span>
          <span :if={@filters["view"] == "active"}> · Work goes on: from the scope to the acceptance. Stuck or stopped work and decisions are not included.</span>
          <span :if={@filters["view"] == "all"}> · Each open ticket, with each priority and each state.</span>
          <span :if={@choice.show == :current && @cycle_summary.counts.unknown > 0}>
            Cycle unknown for {plural(@cycle_summary.counts.unknown, "ticket")}.
          </span>
        </p>
      </section>

      <div class={[
        "grid min-w-0 items-start gap-4",
        if(@ticket,
          do: "lg:grid-cols-[minmax(18rem,0.8fr)_minmax(0,1.4fr)]",
          else: "lg:grid-cols-[minmax(0,1.6fr)_minmax(17rem,1fr)]"
        )
      ]}>
        <section
          id="cycle-priorities"
          aria-label="Ticket list"
          class={[
            "min-w-0 scroll-mt-16",
            @ticket && "hidden lg:block"
          ]}
        >
          <ol id="work-list" phx-update="stream" class="divide-y">
            <li :for={{id, row} <- @streams.issues} id={id}>
              <h2
                :if={row.group}
                data-work-group={to_string(row.for_owner)}
                class={[
                  "flex items-center gap-1.5 px-1 pt-3 pb-1 text-xs font-semibold tracking-wide uppercase sm:px-2",
                  if(row.for_owner,
                    do: "text-amber-800 dark:text-amber-300",
                    else: "text-muted-foreground"
                  )
                ]}
              >
                <.lucide
                  name={if row.for_owner, do: "lucide-user", else: "lucide-bot"}
                  class="size-3.5"
                />
                {row.group}
              </h2>
              <.link
                data-item={row.item}
                patch={work_path(@choice, Map.put(@list, "item", row.item)) <> "#selected-ticket"}
                aria-current={@filters["item"] == row.item && "true"}
                class={[
                  "group grid min-w-0 grid-cols-[minmax(0,1fr)_auto] items-center gap-2 rounded-sm border-l-2 px-1 py-2.5 transition-colors [overflow-wrap:anywhere] hover:bg-muted/60 focus-visible:ring-2 focus-visible:ring-ring sm:px-2",
                  if(@filters["item"] == row.item,
                    do: "border-l-foreground bg-muted/70",
                    else: "border-l-transparent"
                  )
                ]}
              >
                <span class="min-w-0 space-y-1">
                  <span class="line-clamp-2 text-[0.9375rem] leading-snug font-medium">{row.ticket.title}</span>
                  <span class="flex flex-wrap items-center gap-x-2 gap-y-1 text-xs text-muted-foreground">
                    <span class={[
                      "inline-flex items-center gap-1 font-medium",
                      row.ticket.priority == 1 && "text-rose-700 dark:text-rose-300",
                      row.ticket.priority == 2 && "text-amber-800 dark:text-amber-300"
                    ]}>
                      <.lucide name="lucide-signal" class="size-3.5" />{row.priority}
                    </span>
                    <span>{row.ticket.repository} {number(row.ticket.number)}</span>
                    <span
                      :if={row.due}
                      class={["font-medium", row.overdue && "text-rose-700 dark:text-rose-300"]}
                    >{row.due}</span>

                    <span :if={row.ticket.in_cycle == false}>Outside cycle</span>
                  </span>

                  <span class="flex flex-wrap items-center gap-x-2 gap-y-1 text-xs text-muted-foreground">
                    <.work_status row={row} />
                    <span :if={row.summary || row.next != "No recent result"} class="line-clamp-1">{row.summary ||
                      row.next}</span>
                    <span class="sr-only">{owner(row.ticket.assigned)}</span>
                  </span>
                </span>
                <.lucide
                  name="lucide-chevron-right"
                  class="size-4 text-muted-foreground transition-transform group-hover:translate-x-0.5"
                />
              </.link>
            </li>
          </ol>
          <div
            :if={!@board.read_at && @scope_failures == []}
            id="work-unread"
            class="space-y-2 px-4 py-8 text-center"
          >
            <h2 class="font-semibold">
              Koba has not read any tickets yet{@filters["repo"] && " in this repository"}
            </h2>
            <.link
              navigate={~p"/tasks/read-tickets"}
              class={button_variant(%{variant: "outline", size: "sm"}) <> " min-h-11"}
            >See the task that reads tickets</.link>
          </div>
          <div
            :if={!@board.read_at && @scope_failures != []}
            id="work-read-failed"
            role="status"
            class="space-y-2 px-4 py-8 text-center"
          >
            <h2 class="font-semibold">The first read of the tickets failed</h2>
            <p class="text-sm text-muted-foreground">
              Koba has no saved tickets to show. Last try: {read_time(hd(@scope_failures).failed_at)}
            </p>
            <.link
              navigate={~p"/tasks/read-tickets"}
              class={button_variant(%{variant: "outline", size: "sm"}) <> " min-h-11"}
            >See the task that reads tickets</.link>
          </div>
          <div
            :if={@page.count == 0 && @board.read_at}
            id="empty-work"
            class="space-y-2 px-4 py-8 text-center"
          >
            <h2 class="font-semibold">No tickets match these filters</h2>
            <p class="text-sm text-muted-foreground">
              Try another repository or include other cycles and priorities.
            </p>
            <.link
              patch="/?cycle=all&view=all"
              class={button_variant(%{variant: "outline", size: "sm"}) <> " min-h-11"}
            >Show all open tickets</.link>
          </div>
          <div :if={@page.count > @row_limit} class="border-t p-2">
            <.button
              type="button"
              variant="ghost"
              class="h-11 w-full"
              id="work-more"
              phx-click="more-work"
            >
              Show more · {@page.count - @row_limit} left
            </.button>
          </div>
        </section>

        <section
          :if={@ticket}
          id="selected-ticket"
          aria-labelledby="selected-title"
          tabindex="-1"
          class="min-w-0 scroll-mt-20 space-y-4 outline-none"
        >
          <.card id="work-ticket" class="gap-2 rounded-none border-0 bg-transparent py-0 shadow-none">
            <.card_header class="gap-2 px-0">
              <div class="flex flex-wrap items-center justify-between gap-1">
                <.link
                  patch={@list_path <> "#cycle-priorities"}
                  id="back-to-list"
                  class="inline-flex min-h-11 items-center gap-1 text-sm text-muted-foreground hover:text-foreground"
                >
                  <.lucide name="lucide-arrow-left" class="size-4" /> Back to list
                </.link>
                <.link
                  id="full-ticket"
                  navigate={ticket_path(@ticket, @here, @evidence_params)}
                  class="inline-flex min-h-11 items-center gap-1 text-sm font-medium underline-offset-4 hover:underline"
                >
                  Full ticket <.lucide name="lucide-arrow-up-right" class="size-4" />
                </.link>
              </div>
              <div class="flex flex-wrap items-center gap-2 text-xs text-muted-foreground [overflow-wrap:anywhere]">
                <.work_status row={@selected_row} /> {@ticket.repository} {number(@ticket.number)}
              </div>
              <p
                :if={@page.outside}
                role="status"
                id="outside-list"
                class="text-xs text-muted-foreground"
              >
                {outside(@page.reason, @page)}
              </p>
              <h2
                id="selected-title"
                class="text-xl leading-snug font-semibold tracking-tight [overflow-wrap:anywhere]"
              >
                {@ticket.title}
              </h2>
            </.card_header>
            <.card_content class="flex flex-wrap items-center gap-3 px-0">
              <.work_button
                :if={
                  !@owner_test? && !@page.archived && @ticket.finding.state != :done &&
                    (!@asking || !Work.of(@work.active, @ticket))
                }
                ticket={@ticket}
                work={@work}
              />
              <a
                class="inline-flex min-h-11 items-center gap-1.5 text-sm text-muted-foreground hover:text-foreground"
                href={@ticket.url}
              >
                Open the issue <.lucide name="lucide-external-link" class="size-4" />
              </a>
              <%!-- An agent cannot do the test of the owner, so this button is not the first one (#75). --%>
              <.work_button
                :if={
                  @owner_test? && !@page.archived && @ticket.finding.state != :done &&
                    (!@asking || !Work.of(@work.active, @ticket))
                }
                ticket={@ticket}
                work={@work}
                label="Start an agent"
              />
            </.card_content>
          </.card>
          <.no_work_here :if={@work.server?} />
          <.owner_test
            :if={@owner_test?}
            ticket={@ticket}
            asking={@asking}
            run={Work.of(@work.active, @ticket)}
            work={@work}
          />
          <.decision :if={@asking && !only_test?(@asking)} asking={@asking} work={@work} />
          <Timeline.evidence page={@timeline} rows={@streams.results} finding={@ticket.finding} />
        </section>
        <div
          :if={!@ticket && @filters["item"]}
          id="item-unavailable"
          role="status"
          class="order-first min-w-0 space-y-1 rounded-lg border p-4 text-sm [overflow-wrap:anywhere] lg:order-none"
        >
          <p class="font-medium">
            {if @filters["repo"] && ticket_repository(@filters) not in [nil, @filters["repo"]],
              do: "Ticket #{@filters["item"]} is not in the selected repository",
              else: "Koba has no saved ticket #{@filters["item"]}"}
          </p>
          <.link
            patch={@list_path}
            class="inline-flex min-h-11 items-center underline underline-offset-4"
          >
            Return to the list
          </.link>
        </div>
        <div class={["min-w-0 space-y-4", (@ticket || @filters["item"]) && "hidden"]}>
          <section aria-label="Current cycle summary" class="rounded-xl border bg-card p-4 shadow-xs">
            <h2 class="mb-3 text-sm font-semibold">Current cycle</h2>
            <dl class="grid grid-cols-3 gap-2">
              <div
                :for={
                  {label, value} <- [
                    {"Tickets", @cycle_summary.counts.total},
                    {"Active", @cycle_summary.counts.active},
                    {"Need attention", @cycle_summary.counts.attention}
                  ]
                }
                class="flex min-w-0 flex-col-reverse gap-0.5"
              >
                <dt class="text-xs text-muted-foreground">{label}</dt>
                <dd class="text-2xl font-semibold tracking-tight tabular-nums">{value}</dd>
              </div>
            </dl>
            <KobaWeb.DeliveryComponents.timings sample={@timing} repository={@filters["repo"]} />
          </section>
          <.live_component
            module={KobaWeb.StallsComponent}
            id="stalls"
            drafts={@board.drafts.items}
            repository={@filters["repo"]}
            work={@work}
          />
          <.card id="draft-overview" class="min-w-0 gap-3">
            <.card_header class="gap-1">
              <.card_title
                aria-level="2"
                class="flex min-h-11 items-center justify-between gap-2 text-lg"
              >
                Drafts to check
                <.badge variant="secondary">{@board.drafts.counts.total}</.badge>
              </.card_title>
              <.card_description>
                No update for {@board.drafts.counts.days}+ days.
              </.card_description>
            </.card_header>
            <.card_content class="space-y-3 text-sm">
              <p :if={!@board.drafts.counts.read_at} id="drafts-unread">
                No saved read of pull requests yet.
              </p>
              <p
                :if={@board.drafts.counts.stale}
                id="drafts-stale"
                class="font-medium text-amber-800 dark:text-amber-300"
              >
                Some reads are at least a day old. Check the source before you act.
              </p>
              <p :if={@board.drafts.counts.unknown > 0}>
                Update time unknown for {plural(@board.drafts.counts.unknown, "draft")}.
              </p>
              <p :if={@board.drafts.counts.total == 0 && @board.drafts.counts.read_at}>
                No old draft in the saved reads.
              </p>
              <ul id="old-drafts" phx-update="stream" class="divide-y">
                <li :for={{id, draft} <- @streams.drafts} id={id} class="py-3 first:pt-0 last:pb-0">
                  <a
                    href={draft.url}
                    class="group block space-y-1 rounded-md [overflow-wrap:anywhere] focus-visible:outline-ring"
                  >
                    <span class="flex flex-wrap gap-x-2 text-xs text-muted-foreground">
                      <span class="font-semibold text-foreground">{draft.days} days</span>
                      <span>{draft.repository} #{draft.number}</span>
                      <span :if={draft.assignee}>@{draft.assignee}</span>
                    </span>
                    <span class="line-clamp-2 font-medium underline-offset-4 group-hover:underline">{draft.title}</span>
                    <span class="block text-xs text-muted-foreground">{draft.next} · Read {read_time(
                      draft.read_at
                    )}</span>
                  </a>
                </li>
              </ul>
              <.button
                :if={@draft_limit < @board.drafts.counts.total}
                type="button"
                variant="outline"
                class="h-11 w-full"
                id="drafts-more"
                phx-click="more"
              >
                Show more drafts
              </.button>
              <p :if={@board.drafts.counts.read_at} class="text-xs text-muted-foreground">
                Oldest read {read_time(@board.drafts.counts.read_at)}
              </p>
            </.card_content>
          </.card>
        </div>
      </div>

      <details
        id="workspace-details"
        class="space-y-4 border-t pt-2"
        phx-mounted={JS.ignore_attributes("open")}
      >
        <summary class="cursor-pointer py-3 text-sm font-medium">
          Workspace details
        </summary>
        <.card
          :if={@work.asking != %{}}
          id="agent-questions"
          class="border-2 border-amber-500 dark:border-amber-500/70"
        >
          <.card_header>
            <.card_title aria-level="2" class="text-lg">
              Questions of the agents ({map_size(@work.asking)})
            </.card_title>
            <.card_description>
              These agents stopped. Check the reason and the next action.
            </.card_description>
          </.card_header>
          <.card_content>
            <ul class="divide-y">
              <li
                :for={asking <- Enum.sort_by(Map.values(@work.asking), & &1.run.changed_at, DateTime)}
                data-question-of={asking.run.number}
                class="space-y-1 py-3 first:pt-0 last:pb-0"
              >
                <.repository_name repository={asking.run.repository} />
                <p class="text-sm">
                  {if asking.run.number =~ "-", do: asking.run.number, else: "#" <> asking.run.number} {asking.run.title}
                </p>
                <.question_line asking={asking} />
              </li>
            </ul>
          </.card_content>
        </.card>

        <.card :if={@projects != [] or @quiet != []} id="projects">
          <.card_header>
            <.card_title aria-level="2" class="text-lg">Projects ({length(@projects)})</.card_title>
          </.card_header>
          <.card_content class="space-y-4">
            <.project_lines projects={@projects} choice={@choice} />
            <details :if={@quiet != []} id="quiet" phx-mounted={JS.ignore_attributes("open")}>
              <summary class="cursor-pointer text-sm">
                {plural(length(@quiet), "more repository has", "more repositories have")} tickets that nobody started
              </summary>
              <div class="mt-3"><.project_lines projects={@quiet} choice={@choice} /></div>
            </details>
          </.card_content>
        </.card>

        <.closed_with_pulls tickets={@closed} />

        <p :if={@unplaced.count > 0} id="unplaced-count" class="text-sm text-muted-foreground">
          {plural(@unplaced.count, "open ticket has", "open tickets have")} no repository, so the lists do not show this work.
          <span :if={@unplaced.in_cycle > 0}>{@unplaced.in_cycle} of them in the current cycle.</span>
          <.link navigate="/tickets#unplaced" class="underline underline-offset-4">
            See why
          </.link>
        </p>

        <.waiting_card tickets={@waiting} work={@work} />

        <.card :if={@in_work != []} id="in-work">
          <.card_header>
            <.card_title aria-level="2" class="text-lg">
              In work on this computer ({length(@in_work)})
            </.card_title>
            <.card_description>
              These tickets have commits or changes that are not merged.
            </.card_description>
          </.card_header>
          <.card_content>
            <ul class="divide-y">
              <li
                :for={ticket <- @in_work}
                class="flex flex-wrap items-start justify-between gap-4 py-4 first:pt-0 last:pb-0"
              >
                <div class="min-w-0 flex-1 basis-64 space-y-1">
                  <.repository_name repository={ticket.repository} />
                  <p>
                    <.link
                      navigate={ticket_path(ticket, @here)}
                      class="font-medium underline-offset-4 hover:underline"
                    >
                      {number(ticket.number)} {ticket.title}
                    </.link>
                  </p>
                  <.plan_line ticket={ticket} />
                </div>
                <.step step={Koba.Work.step(@work.active, ticket)} />
                <div class="w-40"><.local_work work={ticket.work} /></div>
                <.work_button ticket={ticket} work={@work} />
              </li>
            </ul>
          </.card_content>
        </.card>
      </details>
    </Layouts.app>
    """
  end
end
