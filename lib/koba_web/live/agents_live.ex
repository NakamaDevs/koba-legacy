defmodule KobaWeb.AgentsLive do
  @moduledoc "The agents, their default place, and the Rex servers."
  use KobaWeb, :live_view

  import KobaWeb.QueueComponents

  alias Koba.Work
  alias Koba.Work.{Heavy, Queue}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      assign(socket, page_title: "Agents", last_runs: Work.last(), setting: Work.setting())

    socket = places(socket)
    if connected?(socket) and socket.assigns.heavy, do: send(self(), :load)
    load? = connected?(socket) and not socket.assigns.work.server?
    {:ok, if(load?, do: KobaWeb.WorkHook.load_servers(socket), else: socket)}
  end

  @impl true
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

  # A number out of its range changes nothing. An empty load has the default value again.
  def handle_event("save-heavy", %{"heavy" => params}, socket) do
    load = String.trim(params["load"] || "")

    with {places, ""} when places in 1..20 <- Integer.parse(params["places"] || ""),
         {load, ""} when load == nil or load in 1..10_000 <-
           if(load == "", do: {nil, ""}, else: Integer.parse(load)) do
      :ok = Work.save_setting(heavy_steps: places, load_limit: load)

      {:noreply,
       socket |> assign(setting: Work.setting()) |> places() |> put_flash(:info, "Saved")}
    else
      _ ->
        {:noreply, put_flash(socket, :error, "Write whole numbers: 1 to 20, and 1 to 10,000")}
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
    do: assign(socket, heavy: nil, queue: nil)

  # The load comes from a program, so a change of an agent does not read it again.
  def places(socket) do
    load = socket.assigns[:heavy] && socket.assigns.heavy.load

    assign(socket,
      heavy: %{working: Heavy.working(), waiting: Heavy.waiting(), load: load},
      queue: Queue.view()
    )
  end

  @impl true
  def handle_info(:load, socket) do
    Process.send_after(self(), :load, 15_000)
    {:noreply, assign(socket, heavy: %{socket.assigns.heavy | load: Heavy.load()})}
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
          <h1 class="text-2xl font-semibold tracking-tight">Agents</h1>
          <p :if={!@work.server?} class="text-sm text-muted-foreground">
            Start one from a ticket, or from a list of tickets.
          </p>
        </div>
        <div class="flex flex-wrap gap-2">
          <.link navigate={~p"/steps"} class={button_variant(%{variant: "outline", size: "sm"})}>
            <.lucide name="lucide-list-checks" class="mr-2" /> Instructions of the steps
          </.link>
          <.link navigate={~p"/models"} class={button_variant(%{variant: "outline", size: "sm"})}>
            <.lucide name="lucide-bot" class="mr-2" /> Models
          </.link>
        </div>
      </div>

      <.no_work_here :if={@work.server?} />

      <.card id="agents">
        <.card_header>
          <.card_title class="text-lg">Last agents ({length(@last_runs)})</.card_title>
          <.card_description :if={@last_runs == []}>
            No agent worked on a ticket yet.
          </.card_description>
        </.card_header>
        <.card_content :if={@last_runs != []}>
          <ul class="divide-y">
            <li
              :for={run <- @last_runs}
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
                  Step {run.step} of 20: {step_name(run.step)}
                </p>
                <p class="text-xs text-muted-foreground">
                  {if run.place == "rex",
                    do: "Rex, #{run.server || "this computer"}",
                    else: "Headless"}, {local_time(run.started_at)}
                </p>
              </div>
            </li>
          </ul>
        </.card_content>
      </.card>

      <.queue :if={@queue} queue={@queue} allowed?={@work.allowed?} />

      <.card :if={@heavy} id="heavy">
        <.card_header>
          <.card_title class="text-lg">Heavy steps</.card_title>
          <.card_description>
            The checks, the push, the tests on the main branch, and the release need much of the
            computer. A step without a place waits, and the first one that waits starts first.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <p class="flex flex-wrap gap-x-6 gap-y-1 text-sm text-muted-foreground">
            <span id="heavy-places">
              {length(@heavy.working)} work now, for {@setting.heavy_steps} places on each computer
            </span>
            <span :if={@heavy.load} id="heavy-load">
              Load of this computer {round(@heavy.load)}, limit {@setting.load_limit ||
                Heavy.default_load()}
            </span>
          </p>
          <ul :if={@heavy.working ++ @heavy.waiting != []} class="space-y-2 text-sm">
            <li :for={{run, step} <- @heavy.working} data-heavy="works">
              <.link
                navigate={"/tickets/#{run.repository}/#{run.number}"}
                class="underline-offset-4 hover:underline"
              >
                {Heavy.name(run)}
              </.link>
              <span>works on step {step}</span>
            </li>
            <li :for={run <- @heavy.waiting} data-heavy="waits">
              <.link
                navigate={"/tickets/#{run.repository}/#{run.number}"}
                class="underline-offset-4 hover:underline"
              >
                {Heavy.name(run)}
              </.link>
              <span class="block text-muted-foreground">{run.message}</span>
            </li>
          </ul>
          <form id="heavy-form" phx-submit="save-heavy" class="flex flex-wrap items-end gap-4">
            <label class="space-y-1 text-sm">
              <span class="block font-medium">Heavy steps at the same time</span>
              <.input
                type="number"
                min="1"
                max="20"
                name="heavy[places]"
                value={@setting.heavy_steps}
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
                placeholder={Heavy.default_load()}
              />
            </label>
            <.button :if={@work.allowed?} type="submit" size="sm">Save</.button>
          </form>
          <p class="text-xs text-muted-foreground">
            Above the highest load, a new heavy step waits when more than 80% of the processor is busy too.
          </p>
        </.card_content>
      </.card>

      <.card :if={!@work.server?} id="places">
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
