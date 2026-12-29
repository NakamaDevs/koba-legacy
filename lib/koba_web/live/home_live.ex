defmodule KobaWeb.HomeLive do
  @moduledoc "What is pressing in all repositories."
  use KobaWeb, :live_view

  alias Koba.{Board, Cleanup, Cycle, Observer, Pulls, Trackers, Unplaced, Workspace}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Observer.subscribe()
      Workspace.subscribe()
      Pulls.subscribe()
      Cleanup.subscribe()
    end

    {:ok, socket |> assign(page_title: "Home") |> load()}
  end

  @impl true
  def handle_params(params, _uri, socket), do: {:noreply, assign(socket, choice: choice(params))}

  @impl true
  def handle_info(event, socket)
      when event in [:observed, :workspace_observed, :pulls_observed, :cleanup_observed],
      do: {:noreply, load(socket)}

  defp load(socket) do
    board = Board.report()
    workspace = Workspace.report()

    assign(socket,
      report: board,
      unplaced: Unplaced.report(board.tickets),
      failures: Observer.failures(),
      key_missing?: Trackers.key_missing?(workspace.config),
      closed: Cleanup.open_pulls([], board.tickets),
      config_error: workspace.config_error
    )
  end

  @impl true
  def render(assigns) do
    # Not with the name of the saved value: LiveView would compare it with that one, and not with the
    # last one on the page.
    board = Board.with_agents(assigns.report, assigns.work)
    %{show: show, order: order} = assigns.choice

    in_work =
      board.tickets
      |> Cycle.show(show)
      |> Enum.filter(&(Board.in_work?(&1) and &1.finding.waiting_for != :person))
      |> Cycle.sort(order)

    {projects, quiet} =
      board
      |> Cycle.projects(show, order)
      |> Enum.split_with(&(&1.planned? or &1.active > 0 or &1.in_work > 0))

    assigns =
      assign(assigns,
        board: board,
        in_work: in_work,
        waiting: board.waiting |> Cycle.show(show) |> Cycle.sort_waiting(order),
        projects: projects,
        quiet: quiet
      )

    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Home</h1>
        <p id="last-good-read" class="text-sm text-muted-foreground">
          All repositories. Last good read: {read_time(@board.read_at)}
        </p>
      </div>

      <.config_notice error={@config_error} />
      <.no_linear_key missing?={@key_missing?} />
      <.no_answer failures={@failures} />

      <.card
        :if={@work.asking != %{}}
        id="agent-questions"
        class="border-2 border-amber-500 dark:border-amber-500/70"
      >
        <.card_header>
          <.card_title class="text-lg">
            Questions of the agents ({map_size(@work.asking)})
          </.card_title>
          <.card_description>
            These agents stopped, and each one waits for your decision.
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

      <.cycle_filter page={~p"/"} choice={@choice} tickets={@board.tickets} />

      <.card :if={@projects != [] or @quiet != []} id="projects">
        <.card_header>
          <.card_title class="text-lg">Projects ({length(@projects)})</.card_title>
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
          <.card_title class="text-lg">In work on this computer ({length(@in_work)})</.card_title>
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
                    navigate={ticket_path(ticket)}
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
    </Layouts.app>
    """
  end
end
