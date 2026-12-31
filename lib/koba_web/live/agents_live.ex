defmodule KobaWeb.AgentsLive do
  @moduledoc "The agents, their default place, and the Rex servers."
  use KobaWeb, :live_view

  import KobaWeb.QueueComponents

  alias Koba.Work
  alias Koba.Work.{Capacity, Heavy, Queue}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      assign(socket, page_title: "Agents", last_runs: Work.last(), setting: Work.setting())

    # The filter for one computer (#111). No selection shows all computers.
    socket = assign(socket, computer: nil, computers: Koba.Work.Computer.names())

    socket = assign(socket, metrics: Koba.Work.Metrics.read(), service: Koba.Service.read())

    socket = places(socket)
    if connected?(socket) and socket.assigns.heavy, do: Process.send_after(self(), :load, 2_000)
    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    settings? = params["view"] == "settings"
    work = Map.put(socket.assigns.work, :settings?, settings?)
    title = if settings?, do: "Execution", else: "Queue & runs"
    socket = assign(socket, work: work, page_title: title)
    socket = KobaWeb.ComputerFilter.select(socket, params)
    load? = connected?(socket) and settings? and not work.server? and is_nil(work.servers)
    {:noreply, if(load?, do: KobaWeb.WorkHook.load_servers(socket), else: socket)}
  end

  # The filter only reads, so each visitor can use it.
  @impl true
  def handle_event("computer", params, socket),
    do: {:noreply, KobaWeb.ComputerFilter.patch(socket, ~p"/agents", params)}

  def handle_event(_event, _params, %{assigns: %{work: %{allowed?: false}}} = socket),
    do: {:noreply, put_flash(socket, :error, unknown(socket))}

  def handle_event("save", %{"setting" => params}, socket) do
    folders =
      for {label, folder} <- params["folders"] || %{},
          folder = String.trim(folder),
          folder != "",
          into: %{},
          do: {label, folder}

    server = if params["server"] in [nil, ""], do: nil, else: params["server"]

    if params["place"] in ~w(headless rex) do
      # A server that does not answer now keeps its folder.
      folders =
        Map.merge(
          Map.drop(socket.assigns.setting.folders, Map.keys(params["folders"] || %{})),
          folders
        )

      :ok = Work.save_setting(place: params["place"], server: server, folders: folders)
      {:noreply, socket |> assign(setting: Work.setting()) |> put_flash(:info, "Saved")}
    else
      {:noreply, socket}
    end
  end

  # A blank value restores automatic capacity. An invalid value changes nothing.
  def handle_event("save-heavy", %{"heavy" => params}, socket) do
    with {:ok, places} <- limit(params["places"], Capacity.ceiling()),
         {:ok, load} <- limit(params["load"], 10_000) do
      :ok = Work.save_setting(heavy_steps: places, load_limit: load)

      {:noreply,
       socket |> assign(setting: Work.setting()) |> places() |> put_flash(:info, "Saved")}
    else
      _ ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Use whole numbers from 1 to 20 and 1 to 10,000. Leave a field empty for automatic limits."
         )}
    end
  end

  def handle_event("queue-start", _params, socket) do
    :ok = Queue.start()
    {:noreply, socket |> places() |> put_flash(:info, "The queue works")}
  end

  def handle_event("queue-pause", _params, socket) do
    :ok = Queue.pause()
    {:noreply, socket |> places() |> put_flash(:info, "The queue is paused")}
  end

  def handle_event("queue-move", %{"line" => id, "how" => how}, socket)
      when how in ~w(up down next) do
    # The button can turn off at the end of the list, and "Next" always stays.
    queue(socket, Queue.move(id, String.to_existing_atom(how)), "queue-#{how}-#{id}")
  end

  def handle_event("queue-due", %{"line" => id, "due" => due}, socket),
    do: queue(socket, Queue.due(id, due), "queue-due-#{id}")

  def handle_event("queue-again", %{"line" => id}, socket),
    do: queue(socket, Queue.again(id), "queue-next-#{id}")

  def handle_event("queue-remove", %{"line" => id}, socket),
    do: queue(socket, Queue.remove(id), "queue-state")

  # A release that waits has its own way out of the queue. See `Koba.Releases`.
  def handle_event("release-remove", %{"line" => id}, socket),
    do: queue(socket, Koba.Releases.remove(id), "queue-state")

  def handle_event("queue-cost", %{"cost" => text}, socket) do
    case text |> String.trim() |> String.replace(",", ".") |> Float.parse() do
      {cost, ""} when cost > 0 and cost <= 100_000 -> save_cost(socket, cost)
      :error when text == "" -> save_cost(socket, nil)
      _ -> {:noreply, put_flash(socket, :error, "Write a number of dollars, or nothing")}
    end
  end

  def handle_event("start-server", _params, socket) do
    socket =
      case Work.start_server() do
        {:ok, text} ->
          put_flash(socket, :info, "The Rex server runs. #{String.slice(text, 0, 300)}")

        {:error, message} ->
          put_flash(socket, :error, message)
      end

    {:noreply, KobaWeb.WorkHook.load_servers(socket)}
  end

  @doc false
  def places(%{assigns: %{work: %{server?: true}}} = socket),
    do: assign(socket, heavy: nil, queue: nil, paused: [], aside: [])

  def places(socket) do
    heavy = %{working: Heavy.working(), waiting: Heavy.waiting()}

    socket
    |> assign(heavy: heavy, queue: Queue.view())
    # The runs that are paused, and the tickets that are set aside. See `docs/specs/k87-pause-and-update.md`.
    |> assign(paused: Koba.Work.Pause.list(), aside: Koba.Work.Aside.list())
    |> capacity()
  end

  @impl true
  def handle_info(:load, socket) do
    Process.send_after(self(), :load, 5_000)
    {:noreply, capacity(socket)}
  end

  defp capacity(socket) do
    heavy = socket.assigns.heavy
    limits = Heavy.limits(socket.assigns.setting)
    capacity = Capacity.summary(Heavy.measure(), limits, heavy.working, heavy.waiting)
    assign(socket, heavy: Map.put(heavy, :capacity, capacity))
  end

  defp limit(text, maximum) do
    case String.trim(text || "") do
      "" ->
        {:ok, nil}

      value ->
        case Integer.parse(value) do
          {number, ""} when number >= 1 and number <= maximum -> {:ok, number}
          _ -> :error
        end
    end
  end

  defp save_cost(socket, cost) do
    :ok = Work.save_setting(day_cost: cost)
    {:noreply, socket |> places() |> put_flash(:info, "Saved")}
  end

  # The line moves on the page, and the browser then drops the focus.
  defp queue(socket, result, focus) do
    socket = places(socket)

    case result do
      :ok -> {:noreply, socket |> clear_flash(:error) |> push_event("focus-on", %{id: focus})}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  # Only the agent that asks has the line, and not an earlier one of the same ticket.
  defp asking(work, run) do
    asking = Work.of(work.asking, run)
    if asking && asking.run.id == run.id, do: asking
  end

  defp reason(:ready), do: "Ready"
  defp reason(:slow), do: "Slow computer readings. One step can run."
  defp reason(:unknown), do: "CPU reading unavailable. One step can run."
  defp reason(:memory_warning), do: "Low memory. One step can run."
  defp reason(:disk_warning), do: "Low disk space. One step can run."
  defp reason(:memory), do: "Waiting for free memory."
  defp reason(:disk), do: "Waiting for disk space."
  defp reason(:load), do: "High load and CPU use. New steps wait."
  defp reason(:saturated), do: "High CPU use. New steps wait."
  defp reason(:recovering), do: "Waiting for one more CPU reading below 90%."

  defp pressure(:unknown), do: "Unknown"
  defp pressure(:normal), do: "Normal"
  defp pressure(:warning), do: "Low"
  defp pressure(:critical), do: "Critical"

  defp unknown(socket),
    do:
      KobaWeb.WorkHook.refusal(
        socket.assigns.work,
        "Koba does not know you, so it changes nothing"
      )

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 class="text-2xl font-semibold tracking-tight">{@page_title}</h1>
          <p :if={!@work.server? && !@work.settings?} class="text-sm text-muted-foreground">
            Start one from a ticket, or from a list of tickets.
          </p>
        </div>
        <div :if={!@work.server?} class="flex flex-wrap gap-2">
          <.link
            :if={!@work.settings?}
            patch={~p"/agents?view=settings"}
            class={button_variant(%{variant: "outline", size: "sm"})}
          >
            <.lucide name="lucide-settings" class="mr-2" /> Execution settings
          </.link>
          <.link
            :if={@work.settings?}
            patch={~p"/agents"}
            class={button_variant(%{variant: "outline", size: "sm"})}
          >
            <.lucide name="lucide-list-todo" class="mr-2" /> Queue &amp; runs
          </.link>
        </div>
      </div>

      <.no_work_here :if={@work.server?} />

      <KobaWeb.ComputerFilter.computer_filter
        :if={!@work.settings?}
        names={@computers}
        selected={@computer}
      />

      <.queue
        :if={@queue && !@work.settings?}
        queue={
          %{@queue | works: Enum.filter(@queue.works, &Koba.Work.Computer.on?(&1.run, @computer))}
        }
        allowed?={@work.allowed?}
      />

      <.card :if={@queue && !@work.settings?} id="pause-all">
        <.card_header>
          <.card_title class="text-lg">Pause and update</.card_title>
          <.card_description>
            A pause ends the programs of each step, and waits for no step. The files and the conversations
            stay.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <div :if={@work.allowed?} class="flex flex-wrap gap-2">
            <.button
              id="pause-all-button"
              variant="outline"
              size="sm"
              phx-click="work-pause-all"
              data-confirm="Pause the queue and all agents that work on tickets?"
            >
              <.lucide name="lucide-circle-pause" class="mr-2" /> Pause all
            </.button>
            <.button
              id="continue-all-button"
              variant="outline"
              size="sm"
              phx-click="work-continue-all"
            >
              <.lucide name="lucide-play" class="mr-2" /> Continue all
            </.button>
          </div>
          <ul :if={@paused != []} id="paused-runs" class="divide-y text-sm">
            <li
              :for={run <- Koba.Work.Computer.only(@paused, @computer)}
              id={"paused-" <> run.id}
              class="space-y-1 py-2"
            >
              <.link
                navigate={"/tickets/#{run.repository}/#{run.number}"}
                class="font-medium underline"
              >
                {run.repository}#{run.number}
              </.link>
              <span class="text-muted-foreground">
                step {run.step || 1} · {if run.pause == "pausing", do: "pauses", else: "paused"}
              </span>
              <p class="wrap-anywhere text-muted-foreground">{Koba.Work.Pause.text(run)}</p>
              <KobaWeb.ComputerFilter.computer_name run={run} />
            </li>
          </ul>
          <div :if={@aside != []} class="space-y-1">
            <h3 class="text-sm font-semibold">Set aside</h3>
            <ul id="aside-tickets" class="divide-y text-sm">
              <li
                :for={line <- @aside}
                id={"aside-line-#{line.id}"}
                class="flex flex-wrap items-center gap-x-3 gap-y-1 py-2"
              >
                <.link
                  navigate={"/tickets/#{line.repository}/#{line.number}"}
                  class="font-medium underline"
                >
                  {line.repository}#{line.number}
                </.link>
                <span class="min-w-0 wrap-anywhere text-muted-foreground">
                  {Koba.Work.Aside.text(line)}
                </span>
                <.button
                  :if={@work.allowed?}
                  variant="outline"
                  size="sm"
                  phx-click="work-back"
                  phx-value-repository={line.repository}
                  phx-value-number={line.number}
                >
                  <.lucide name="lucide-undo-2" class="mr-2" /> Bring back
                </.button>
              </li>
            </ul>
          </div>
          <details :if={@work.allowed?} id="update-koba">
            <summary class="cursor-pointer text-sm">Update Koba</summary>
            <form id="update-koba-form" phx-submit="work-update" class="mt-3 space-y-2">
              <label class="block w-72 max-w-full space-y-1 text-sm">
                <span class="font-medium">Release</span>
                <.input id="update-version" type="text" name="version" value="" placeholder="v0.33.0" />
              </label>
              <p class="text-xs text-muted-foreground">
                Without a release, Koba takes the newest one. Koba builds it, makes a backup, and starts
                again. The agents in Rex go on.
              </p>
              <label class="flex items-center gap-2 text-sm">
                <input
                  type="checkbox"
                  name="confirm"
                  value="true"
                  class="size-4 rounded border-input"
                />
                <span>Also when the restart ends work that Koba knows</span>
              </label>
              <.button type="submit" variant="outline" size="sm" phx-disable-with="Starts…">
                <.lucide name="lucide-download" class="mr-2" /> Update Koba
              </.button>
            </form>
          </details>
        </.card_content>
      </.card>

      <KobaWeb.StallComponents.numbers
        :if={!@work.settings? && !@work.server?}
        metrics={@metrics}
        service={@service}
      />

      <.card :if={!@work.settings?} id="agents">
        <.card_header>
          <.card_title class="text-lg">
            Last agents ({length(Koba.Work.Computer.only(@last_runs, @computer))})
          </.card_title>
          <.card_description :if={@last_runs == []}>
            No agent worked on a ticket yet.
          </.card_description>
          <.card_description
            :if={@last_runs != [] and Koba.Work.Computer.only(@last_runs, @computer) == []}
            id="no-agent-on-computer"
          >
            None of the last agents worked on {@computer}.
          </.card_description>
        </.card_header>
        <.card_content :if={Koba.Work.Computer.only(@last_runs, @computer) != []}>
          <ul class="divide-y">
            <li
              :for={run <- Koba.Work.Computer.only(@last_runs, @computer)}
              data-run={run.id}
              class="flex flex-wrap items-start justify-between gap-4 py-4 first:pt-0 last:pb-0"
            >
              <div class="min-w-0 flex-1 basis-64 space-y-1">
                <.repository_name repository={run.repository} />
                <p>
                  <.link
                    navigate={"/tickets/#{run.repository}/#{run.number}"}
                    class="font-medium underline-offset-4 hover:underline"
                  >
                    {if run.number =~ "-", do: run.number, else: "#" <> run.number} {run.title}
                  </.link>
                </p>
                <.question_line asking={asking(@work, run)} />
                <p
                  :if={run.message && !asking(@work, run)}
                  class="line-clamp-2 text-sm text-muted-foreground"
                >
                  {KobaWeb.Markdown.plain(run.message)}
                </p>
              </div>
              <div class="space-y-1 text-sm">
                <.work_state run={run} asking={asking(@work, run)} />
                <p :if={run.step} class="text-muted-foreground">
                  {Koba.Work.StepsList.place_text(run)}
                </p>
                <p class="text-xs text-muted-foreground">
                  {if run.place == "rex", do: "Rex", else: "Headless"}, {local_time(run.started_at)}
                </p>
                <p><KobaWeb.ComputerFilter.computer_name run={run} /></p>
                <.button
                  :if={
                    run.held == "correction" and run.queued_at != nil and !run.finished_at and
                      @work.allowed?
                  }
                  id={"continue-held-" <> run.id}
                  size="sm"
                  variant="outline"
                  phx-click="work-continue-held"
                  phx-value-id={run.id}
                  phx-disable-with="Continues…"
                >
                  <.lucide name="lucide-play" class="mr-2" /> Continue without the correction
                </.button>
              </div>
            </li>
          </ul>
        </.card_content>
      </.card>

      <.card :if={@heavy} id="heavy">
        <.card_header>
          <.card_title class="text-lg">Heavy steps</.card_title>
          <.card_description>
            Koba adjusts starts for checks, pushes, tests on main and releases.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <p id="capacity-state" data-cause={@heavy.capacity.cause} class="text-sm font-medium">
            This computer · {reason(@heavy.capacity.cause)}
          </p>
          <div class="flex flex-wrap gap-x-6 gap-y-2 text-sm">
            <span id="heavy-places">
              {@heavy.capacity.running} running · {@heavy.capacity.waiting} waiting
            </span>
            <span id="capacity-target">
              {@heavy.capacity.target} places now · {@heavy.capacity.available} free
            </span>
            <span id="capacity-ceiling">
              Maximum {@heavy.capacity.maximum} {if @heavy.capacity.automatic, do: "(automatic)"}
            </span>
          </div>
          <dl class="grid grid-cols-2 gap-3 text-sm sm:grid-cols-5">
            <div>
              <dt class="text-muted-foreground">CPU</dt>
              <dd id="capacity-cpu">
                {if @heavy.capacity.processor, do: "#{@heavy.capacity.processor}%", else: "Unknown"}
                <span :if={@heavy.capacity.cores}>· {@heavy.capacity.cores} cores</span>
              </dd>
            </div>
            <div>
              <dt class="text-muted-foreground">Load / limit</dt>
              <dd id="heavy-load">
                {if @heavy.capacity.load,
                  do: Float.round(@heavy.capacity.load * 1.0, 1),
                  else: "Unknown"} / {@heavy.capacity.load_limit}
              </dd>
            </div>
            <div>
              <dt class="text-muted-foreground">Free memory</dt>
              <dd id="capacity-memory">{pressure(@heavy.capacity.memory)}</dd>
            </div>
            <div>
              <dt class="text-muted-foreground">Free disk space</dt>
              <dd id="capacity-disk">{pressure(@heavy.capacity.disk)}</dd>
            </div>
            <div>
              <dt class="text-muted-foreground">Last reading</dt>
              <dd id="capacity-age">
                {if @heavy.capacity.age, do: "#{@heavy.capacity.age} s ago", else: "Unknown"}
                <span :if={@heavy.capacity.duration_ms}>· {@heavy.capacity.duration_ms} ms</span>
              </dd>
            </div>
          </dl>
          <ul :if={@heavy.capacity.remote != []} class="divide-y text-sm wrap-anywhere">
            <li
              :for={item <- @heavy.capacity.remote}
              data-capacity-server={item.server}
              class="flex flex-wrap items-center gap-x-4 gap-y-1 py-2"
            >
              <span class="font-medium">{item.server}</span>
              <span>{item.running} running · {item.waiting} waiting</span>
              <span>{item.target} places · {item.available} free</span>
              <span class="text-muted-foreground">No readings</span>
            </li>
          </ul>
          <ul
            :if={!@work.settings? && (@heavy.working != [] || @heavy.waiting != [])}
            class="space-y-2 text-sm wrap-anywhere"
          >
            <li :for={{run, step} <- @heavy.working} data-heavy="works">
              <.link
                navigate={"/tickets/#{run.repository}/#{run.number}"}
                class="underline-offset-4 hover:underline"
              >
                {Heavy.name(run)}
              </.link>
              <span>works on step {step}</span>
              <span :if={run.server}>on {run.server}</span>
            </li>
            <li :for={run <- @heavy.waiting} data-heavy="waits">
              <.link
                navigate={"/tickets/#{run.repository}/#{run.number}"}
                class="underline-offset-4 hover:underline"
              >
                {Heavy.name(run)}
              </.link>
              <span :if={run.server}>on {run.server}</span>
              <span class="block text-muted-foreground">{run.message}</span>
            </li>
          </ul>
          <details :if={@work.settings? && @work.allowed?} id="capacity-settings" class="space-y-3">
            <summary class="cursor-pointer text-sm font-medium">Set limits</summary>
            <p class="text-sm text-muted-foreground">
              Leave fields empty for automatic limits. Each remote server gets one place unless you set a maximum.
              High load stops new steps only when CPU use reaches 80%.
            </p>
            <p :if={!@setting.load_limit} id="capacity-profile" class="text-sm text-muted-foreground">
              {if @heavy.capacity.samples < 3,
                do: "Koba uses six per logical processor until it has three calm readings.",
                else:
                  "Koba uses the median of #{@heavy.capacity.samples} calm readings plus one per logical processor."}
            </p>
            <form id="heavy-form" phx-submit="save-heavy" class="flex flex-wrap items-end gap-4">
              <label class="space-y-1 text-sm">
                <span class="block font-medium">Maximum per computer</span>
                <.input
                  type="number"
                  min="1"
                  max={Capacity.ceiling()}
                  name="heavy[places]"
                  value={@setting.heavy_steps}
                  placeholder="Automatic"
                />
              </label>
              <label class="space-y-1 text-sm">
                <span class="block font-medium">Highest load</span>
                <.input
                  type="number"
                  min="1"
                  max="10000"
                  name="heavy[load]"
                  value={@setting.load_limit}
                  placeholder={@heavy.capacity.load_limit}
                />
              </label>
              <.button :if={@work.allowed?} type="submit" size="sm">Save</.button>
            </form>
          </details>
        </.card_content>
      </.card>

      <.queue_limit :if={@queue && @work.settings?} queue={@queue} allowed?={@work.allowed?} />

      <.card :if={!@work.server? && @work.settings?} id="places">
        <.card_header>
          <.card_title class="text-lg">Where an agent works</.card_title>
          <.card_description>
            This is the default of the form. You can select another place for each agent. The default
            place is also for plans and for the reports of reviews. Their Rex sessions are always on
            this computer, and each one closes when its model ends.
          </.card_description>
        </.card_header>
        <.card_content>
          <form id="places-form" phx-submit="save" class="space-y-4">
            <label class="flex items-center gap-2 text-sm">
              <input
                type="radio"
                name="setting[place]"
                value="headless"
                checked={@setting.place == "headless"}
              /> Headless on this computer
            </label>
            <label class="flex items-center gap-2 text-sm">
              <input type="radio" name="setting[place]" value="rex" checked={@setting.place == "rex"} />
              A session on a Rex server
            </label>

            <div class="overflow-x-auto">
              <.table>
                <.table_header>
                  <.table_row>
                    <.table_head>Default</.table_head>
                    <.table_head>Rex server</.table_head>
                    <.table_head>State</.table_head>
                    <.table_head>Folder of the repositories</.table_head>
                  </.table_row>
                </.table_header>
                <.table_body>
                  <.table_row
                    :for={server <- @work.servers || []}
                    data-server={server.label || "local"}
                  >
                    <.table_cell>
                      <input
                        type="radio"
                        name="setting[server]"
                        value={server.label || ""}
                        checked={@setting.server == server.label}
                        aria-label={"Use #{server.label || "this computer"} as the default"}
                      />
                    </.table_cell>
                    <.table_cell>
                      <p class="font-medium">{server.label || "This computer"}</p>
                      <p :if={server.address} class="text-xs break-all text-muted-foreground">
                        {server.address}
                      </p>
                      <p :if={!server.label && server.reachable? && !server.address} class="text-xs">
                        It is not on your tailnet.
                      </p>
                    </.table_cell>
                    <.table_cell class="whitespace-nowrap">
                      <span :if={server.reachable?} class="text-emerald-700 dark:text-emerald-400">
                        answers
                      </span>
                      <span :if={!server.reachable?} class="text-red-700 dark:text-red-400">no answer</span>
                      <.button
                        :if={!server.label && !(server.reachable? && server.address)}
                        type="button"
                        variant="outline"
                        size="sm"
                        phx-click="start-server"
                        phx-disable-with="Starting…"
                      >
                        Start it on the tailnet
                      </.button>
                    </.table_cell>
                    <.table_cell>
                      <code :if={!server.label} class="text-xs">
                        {Application.fetch_env!(:koba, :workspace)}
                      </code>
                      <.input
                        :if={server.label}
                        type="text"
                        name={"setting[folders][#{server.label}]"}
                        value={@setting.folders[server.label]}
                        placeholder="~/Developer/projects"
                        aria-label={"Folder of the repositories on #{server.label}"}
                      />
                    </.table_cell>
                  </.table_row>
                </.table_body>
              </.table>
            </div>
            <p :if={!@work.servers} class="text-sm">Koba looks for the servers…</p>
            <p class="text-xs text-muted-foreground">
              The servers come from <code>rex hosts</code>. On another computer, the clones need the same
              names below this folder, and Claude Code must be signed in there.
            </p>
            <.button :if={@work.allowed?} type="submit" size="sm">Save</.button>
          </form>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
