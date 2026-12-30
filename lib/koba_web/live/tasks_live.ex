defmodule KobaWeb.TasksLive do
  @moduledoc "All tasks that Koba does at fixed times."
  use KobaWeb, :live_view

  alias Koba.{Tasks, Workspace}
  alias Koba.Planner.Source
  alias Koba.Tasks.{Findings, Fix}

  # The open findings that the page shows.
  @findings 30

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Tasks.subscribe()
      Workspace.subscribe()
    end

    {:ok, socket |> assign(page_title: "Tasks") |> load()}
  end

  # This page has no check of a person. On a server, nobody starts a task.
  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{server?: true}}} = socket),
    do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  def handle_event("run", %{"id" => id}, socket) do
    socket =
      with %{} = task <- Tasks.find(id), {:error, message} <- Tasks.start(task) do
        put_flash(socket, :error, message)
      else
        nil -> put_flash(socket, :error, "This task is no longer in koba.json")
        {:ok, :started} -> clear_flash(socket)
        {:ok, :queued} -> put_flash(socket, :info, "#{Tasks.find(id)["name"]} waits for its turn")
      end

    {:noreply, load(socket)}
  end

  # The draft of a ticket from a finding. A second click opens the first draft.
  def handle_event("finding", %{"do" => "draft"} = params, socket),
    do: handle_event("draft", params, socket)

  def handle_event("finding", params, socket), do: handle_event("fix", params, socket)

  def handle_event("draft", %{"finding" => id} = params, socket) do
    case Fix.draft_only(String.to_integer(id), blank(params["repository"])) do
      {:ok, plan, _new} -> {:noreply, push_navigate(socket, to: Source.path(plan))}
      {:error, _code, text} -> {:noreply, socket |> put_flash(:error, text) |> load()}
    end
  end

  # The ticket and its place in the queue. The tracker can be slow, so the page does not wait for it.
  def handle_event("fix", %{"finding" => id} = params, socket) do
    page = self()
    id = String.to_integer(id)
    repository = blank(params["repository"])

    Task.Supervisor.start_child(Koba.Work.Programs, fn ->
      send(page, {:fixed, id, Fix.run(id, repository)})
    end)

    {:noreply, assign(socket, fixing: MapSet.put(socket.assigns.fixing, id))}
  end

  def handle_event("unqueue", %{"number" => number}, socket) do
    Tasks.remove(String.to_integer(number))
    {:noreply, load(socket)}
  end

  def handle_event("dismiss", %{"id" => id}, socket) do
    Tasks.Watch.dismiss(id)
    {:noreply, load(socket)}
  end

  @impl true
  def handle_info({:fixed, id, result}, socket) do
    socket = assign(socket, fixing: MapSet.delete(socket.assigns.fixing, id))

    socket =
      case result do
        {:ok, %{added_to_queue: true} = ticket} ->
          put_flash(socket, :info, "Ticket #{ticket.number} is in the queue now")

        {:ok, ticket} ->
          put_flash(
            socket,
            :info,
            "Ticket #{ticket.number} is already in the queue, or it had a run"
          )

        {:error, _code, text} ->
          put_flash(socket, :error, text)
      end

    {:noreply, load(socket)}
  end

  def handle_info({:task_changed, _}, socket),
    do: {:noreply, KobaWeb.Refresh.soon(socket, &load/1)}

  def handle_info(:refresh, socket), do: {:noreply, KobaWeb.Refresh.due(socket, &load/1)}
  def handle_info(:workspace_observed, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {reads, others} = Enum.split_with(Tasks.overview(), &Tasks.read?(&1.task))
    {boards, others} = Enum.split_with(others, &Tasks.board?(&1.task))
    {programs, reviews} = Enum.split_with(others, &Tasks.program?(&1.task))

    findings =
      if socket.assigns.work.server?,
        do: [],
        else:
          Findings.all()
          |> Enum.filter(&(&1.state == "open"))
          |> Enum.take(@findings)
          |> Findings.with_tickets()

    assign(socket,
      reads: reads,
      reviews: reviews,
      programs: programs,
      boards: boards,
      findings: findings,
      fixing: socket.assigns[:fixing] || MapSet.new(),
      repositories: Source.repositories(%{}),
      alerts: Tasks.Watch.open_alerts(),
      config_error: Workspace.config_error(),
      queue: Tasks.queue(),
      lanes: Tasks.Lanes.status()
    )
  end

  defp blank(""), do: nil
  defp blank(text), do: text

  defp next_text(%{paused?: true}), do: "Paused"
  # A regular read waits while nothing is open (#168).
  defp next_text(%{waits: "" <> _}), do: "Waits for work"
  defp next_text(%{next: nil, task: %{"schedule" => nil}}), do: "None"
  defp next_text(%{next: nil}), do: "Soon"
  defp next_text(row), do: local_time(row.next)

  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :act?, :boolean, required: true, doc: "whether a row has its button"

  defp task_table(assigns) do
    ~H"""
    <.table id={@id}>
      <.table_header>
        <.table_row>
          <.table_head>Task</.table_head>
          <.table_head>Schedule</.table_head>
          <.table_head>Next time</.table_head>
          <.table_head>Last run</.table_head>
          <.table_head :if={@act?}><span class="sr-only">Start</span></.table_head>
        </.table_row>
      </.table_header>
      <.table_body>
        <.table_row :for={row <- @rows} id={"task-" <> row.task["id"]}>
          <.table_cell class="min-w-56">
            <.link
              navigate={task_path(row.task["id"])}
              class="font-medium underline-offset-4 hover:underline"
            >
              {row.task["name"]}
            </.link>
            <p class="text-xs text-muted-foreground">{Tasks.about(row.task)}</p>
          </.table_cell>
          <.table_cell class="whitespace-nowrap">{Tasks.schedule_text(row.task)}</.table_cell>
          <.table_cell class="whitespace-nowrap" data-column="next">
            {next_text(row)}
            <p
              :if={row[:waits] && !row.paused?}
              data-waits
              class="max-w-64 whitespace-normal text-xs text-muted-foreground"
            >
              {row.waits}
            </p>
          </.table_cell>
          <.table_cell data-column="last">
            <%= if row.run do %>
              <.task_state state={row.run.state} />
              <p class="text-xs text-muted-foreground">
                {Tasks.now_at(row) || local_time(row.run.started_at)}
              </p>
            <% else %>
              <span class="whitespace-nowrap text-muted-foreground">No run yet</span>
            <% end %>
          </.table_cell>
          <.table_cell :if={@act?} class="text-right">
            <.button
              id={"run-" <> row.task["id"]}
              size="sm"
              variant="outline"
              phx-click="run"
              phx-value-id={row.task["id"]}
              disabled={row.run != nil and row.run.state == "running"}
              aria-label={"Run now: " <> row.task["name"]}
            >
              <.lucide name="lucide-play" class="mr-1.5 size-3.5" /> Run now
            </.button>
          </.table_cell>
        </.table_row>
      </.table_body>
    </.table>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Tasks</h1>
        <p class="text-sm text-muted-foreground">
          What Koba does at fixed times. Open a task to see its workflow. The times are those
          of the computer that runs Koba.
        </p>
        <.link
          id="repository-tasks"
          navigate={~p"/repository-tasks"}
          class="mt-2 inline-flex items-center gap-1.5 text-sm font-medium underline-offset-4 hover:underline"
        >
          <.lucide name="lucide-code" class="size-4" /> See every task of every repository
        </.link>
      </div>

      <.no_work_here :if={@work.server?} />

      <.config_notice error={@config_error} />
      <.task_alerts alerts={@alerts} act?={!@work.server?} />
      <.task_queue queue={@queue} lanes={@lanes} act?={!@work.server?} />

      <.card :if={!@work.server?} id="project-reviews">
        <.card_header>
          <.card_title class="text-lg">Project reviews</.card_title>
          <.card_description>
            Daily and weekly work from <code>tasks</code> in <code>koba.json</code>.
          </.card_description>
        </.card_header>
        <.card_content class="relative overflow-x-auto">
          <.task_table :if={@reviews != []} id="reviews" rows={@reviews} act?={true} />
          <p :if={@reviews == []} id="no-reviews" class="text-sm text-muted-foreground">
            There is no review yet. Add one to <code>tasks</code> in <code>koba.json</code>.
          </p>
        </.card_content>
      </.card>

      <.card :if={@programs != []} id="programs">
        <.card_header>
          <.card_title class="text-lg">Programs</.card_title>
          <.card_description>
            Work that Koba does by itself, and the tasks of <code>tasks</code>
            in <code>koba.json</code>
            that have a <code>kind</code>. A task with your sign-ins starts only from this page.
          </.card_description>
        </.card_header>
        <.card_content class="relative overflow-x-auto">
          <.task_table id="program-tasks" rows={@programs} act?={true} />
        </.card_content>
      </.card>

      <.card :if={@findings != []} id="findings">
        <.card_header>
          <.card_title class="text-lg">Open findings ({length(@findings)})</.card_title>
          <.card_description>
            What failed in the tasks, and did not pass again. The same failure on many days is one finding.
            A draft writes to no tracker. "Correct" makes the ticket in the repository of the finding, and adds
            it to the queue.
          </.card_description>
        </.card_header>
        <.card_content>
          <ul class="divide-y">
            <li
              :for={finding <- @findings}
              id={"finding-#{finding.id}"}
              class="flex flex-wrap items-center justify-between gap-3 py-3"
            >
              <div class="min-w-0 text-sm">
                <.link
                  navigate={task_path(finding.task) <> "?run=#{finding.run}"}
                  class="font-medium break-words underline-offset-4 hover:underline"
                >
                  {finding.name}
                </.link>
                <p class="text-xs text-muted-foreground">
                  {finding.repository || finding.project || finding.task}. Failed {if finding.count ==
                                                                                        1,
                                                                                      do: "one time",
                                                                                      else:
                                                                                        "#{finding.count} times since #{local_time(finding.first_at)}"}, the last one {local_time(
                    finding.last_at
                  )}.
                </p>
                <p :if={finding.ticket} class="text-xs" data-ticket={finding.ticket.state}>
                  <%= if finding.ticket.number do %>
                    Ticket <a
                      href={finding.ticket.url}
                      target="_blank"
                      rel="noopener noreferrer"
                      class="underline underline-offset-4"
                    >{finding.ticket.number}</a>{if finding.ticket.done?, do: " is done."}
                  <% else %>
                    It has a draft.
                  <% end %>
                </p>
              </div>
              <form
                id={"finding-form-#{finding.id}"}
                phx-submit="finding"
                class="flex shrink-0 flex-wrap items-center gap-2"
              >
                <input type="hidden" name="finding" value={finding.id} />
                <select
                  :if={finding.repository == nil and finding.ticket == nil}
                  name="repository"
                  aria-label={"Repository for the ticket of " <> finding.name}
                  class="h-9 rounded-md border bg-background px-2 text-sm"
                >
                  <option value="">Select the repository</option>
                  <option :for={name <- @repositories} value={name}>{name}</option>
                </select>
                <.button
                  id={"draft-#{finding.id}"}
                  size="sm"
                  variant="outline"
                  name="do"
                  value="draft"
                >
                  {if finding.ticket, do: "Open the draft", else: "Make a draft"}
                </.button>
                <.button
                  id={"fix-#{finding.id}"}
                  size="sm"
                  name="do"
                  value="fix"
                  disabled={finding.id in @fixing}
                >
                  <.lucide name="lucide-wrench" class="mr-1.5 size-3.5" />
                  {if finding.id in @fixing, do: "Koba works", else: "Correct"}
                </.button>
              </form>
            </li>
          </ul>
        </.card_content>
      </.card>

      <.card :if={@boards != []} id="project-boards">
        <.card_header>
          <.card_title class="text-lg">Boards</.card_title>
          <.card_description>
            The boards with <code>board</code>
            in <code>koba.json</code>. Koba shows each change first, and
            changes GitHub only after you accept it.
          </.card_description>
        </.card_header>
        <.card_content class="relative overflow-x-auto">
          <.task_table id="boards" rows={@boards} act?={true} />
        </.card_content>
      </.card>

      <.card id="regular-reads">
        <.card_header>
          <.card_title class="text-lg">Regular reads</.card_title>
          <.card_description>Koba's own work, which keeps the other pages current.</.card_description>
        </.card_header>
        <.card_content class="relative overflow-x-auto">
          <.task_table id="reads" rows={@reads} act?={!@work.server?} />
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
