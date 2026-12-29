defmodule KobaWeb.TicketLive do
  use KobaWeb, :live_view

  import KobaWeb.RunLocation

  alias Koba.{Flow, Work}

  # An observation gets old without an event, so the page reads its age again.
  @location_every :timer.seconds(30)

  @impl true
  def mount(%{"owner" => owner, "name" => name, "number" => number} = params, _session, socket) do
    # GitHub has 7, and Linear has APP-7.
    number = if number =~ ~r/\A\d+\z/, do: String.to_integer(number), else: number

    with {:ok, ticket} <- Koba.Board.ticket("#{owner}/#{name}", number) do
      if connected?(socket), do: Process.send_after(self(), :run_location, @location_every)

      {:ok,
       socket
       |> assign(location_read: 0, ticket: ticket, page_title: "#{name} #{number(number)}")
       |> KobaWeb.WorkHook.load_runs(ticket)
       |> KobaWeb.WorkHook.show_question()}
    else
      _ ->
        back = return_path(params["back"]) || ~p"/tickets"
        {:ok, socket |> put_flash(:error, "Ticket not found") |> push_navigate(to: back)}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    # Only a list in Koba is a target. The links of the evidence keep it.
    back = return_path(params["back"])
    base = ticket_path(socket.assigns.ticket, back)
    {:noreply, socket |> assign(back: back) |> KobaWeb.Timeline.load(params, base)}
  end

  @impl true
  def handle_info(:run_location, socket) do
    Process.send_after(self(), :run_location, @location_every)
    {:noreply, update(socket, :location_read, &(&1 + 1))}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  # The place of the ticket in the list.
  defp back_to("/tickets" <> _ = back, ticket),
    do: "#{back}#ticket-#{slug(ticket.repository)}-#{ticket.number}"

  defp back_to(back, _ticket), do: back <> "#selected-ticket"

  defp early([run | _], %{questions: [_ | _] = questions}),
    do: %{run: run, questions: questions, texts: Enum.map(questions, & &1.parts["question"])}

  defp early(_runs, _story), do: nil

  @impl true
  def render(assigns) do
    asking = Work.of(assigns.work.asking, assigns.ticket)
    active = Work.of(assigns.work.active, assigns.ticket)

    finding = Koba.Board.with_agent(assigns.ticket, assigns.work).finding

    assigns =
      assign(assigns,
        # Not a new `ticket`: LiveView would compare it with the saved one, and not with the last
        # one on the page.
        finding: finding,
        location: if(run = List.first(assigns.runs), do: Koba.Inspection.Location.read(run)),
        open_pulls:
          if(finding.rule == "issue_closed",
            do: Enum.filter(assigns.ticket.pulls, &(&1.state in [:open, :stuck, :draft])),
            else: []
          ),
        step: Work.step(assigns.work.active, assigns.ticket),
        asking: asking,
        # The page shows a question also when Koba still works on the steps before it.
        callout: asking || early(assigns.runs, assigns.story),
        # Then the steps are in the card of the agent. A closed ticket is at step 20, also when its
        # agent stopped before.
        steps?: assigns.story != nil and (active != nil or finding.state != :done),
        # The callout says it. Without an active agent, the button starts one, so it stays.
        decides?: asking != nil and active != nil
      )

    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <.link
        :if={@back}
        id="back-to-work"
        navigate={back_to(@back, @ticket)}
        class="inline-flex min-h-11 items-center gap-1 text-sm font-medium hover:underline"
      >
        <.lucide name="lucide-arrow-left" class="size-4" />
        {if String.starts_with?(@back, "/tickets"), do: "Back to tickets", else: "Back to Work"}
      </.link>
      <.breadcrumb>
        <.breadcrumb_list>
          <.breadcrumb_item>
            <.link navigate={~p"/tickets"} class="transition-colors hover:text-foreground">
              Tickets
            </.link>
          </.breadcrumb_item>
          <.breadcrumb_separator />
          <.breadcrumb_item>
            <.link
              navigate={tickets_path([@ticket.repository])}
              class="transition-colors hover:text-foreground"
            >
              {@ticket.repository}
            </.link>
          </.breadcrumb_item>
          <.breadcrumb_separator />
          <.breadcrumb_item>
            <.breadcrumb_page>{number(@ticket.number)}</.breadcrumb_page>
          </.breadcrumb_item>
        </.breadcrumb_list>
      </.breadcrumb>

      <div class="flex flex-wrap items-start justify-between gap-4">
        <div class="space-y-2">
          <h1 class="text-2xl font-semibold tracking-tight">
            {number(@ticket.number)} {@ticket.title}
          </h1>
          <.state_badge finding={@finding} board_status={@ticket.board_status} />
        </div>
        <div class="flex items-center gap-2">
          <.work_button :if={!@decides?} ticket={@ticket} work={@work} />
          <a href={@ticket.url} class={button_variant(%{variant: "outline", size: "sm"})}>
            Open the issue <.lucide name="lucide-external-link" class="ml-2" />
          </a>
        </div>
      </div>

      <.closed_with_pulls tickets={
        if @open_pulls == [], do: [], else: [%{@ticket | pulls: @open_pulls}]
      } />

      <.no_work_here :if={@work.server?} />

      <.decision :if={@callout} asking={@callout} work={@work} />

      <KobaWeb.Timeline.evidence page={@timeline} rows={@streams.results} finding={@finding} />

      <.card :if={@runs != []} id="agent">
        <.card_header>
          <.card_title class="text-lg">Agent</.card_title>
          <.card_description>
            <span :if={@story}>Koba does one step after the other, and decides by itself.</span>
            <span :if={!@story}>
              The agent says its own step. Below, Git, the pull requests, and the board also count.
            </span>
            <.link
              navigate={~p"/steps?#{[repo: @ticket.repository]}"}
              class="underline underline-offset-4"
            >
              Change the instructions
            </.link>
          </.card_description>
        </.card_header>
        <.card_content class="space-y-6">
          <.story_run :if={@story} run={hd(@runs)} story={@story} work={@work} asking={@asking} />
          <.work_run :if={!@story} run={hd(@runs)} work={@work} asking={@asking} />
          <details :if={tl(@runs) != []} id="earlier-agents">
            <summary class="cursor-pointer text-sm">Earlier agents ({length(@runs) - 1})</summary>
            <ul class="mt-2 divide-y text-sm">
              <li :for={run <- tl(@runs)} class="space-y-1 py-2">
                <p class="flex flex-wrap gap-3">
                  <.work_state run={run} />
                  <span class="text-muted-foreground">{local_time(run.started_at)}</span>
                </p>
                <p class="line-clamp-3">{KobaWeb.Markdown.plain(run.message)}</p>
              </li>
            </ul>
          </details>
        </.card_content>
      </.card>

      <.run_location :if={@location} location={@location} />

      <.card :if={@step && !@steps?} id="step">
        <.card_header>
          <.card_title class="text-lg">
            Step {@step.number} of 20: {@step.name}
          </.card_title>
          <.card_description>
            {@step.reason} Koba does not check the earlier steps one by one.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <.progress value={@step.number * 5} class="h-2" aria-label="Steps" />
          <ol id="steps" class="grid gap-x-6 gap-y-1 text-sm sm:grid-cols-2 lg:grid-cols-4">
            <li
              :for={{number, name} <- Koba.Tickets.Progress.steps()}
              aria-current={number == @step.number && "step"}
              class={[
                "flex items-center gap-2",
                number == @step.number && "font-semibold",
                number > @step.number && "text-muted-foreground"
              ]}
            >
              <.lucide name={
                cond do
                  number < @step.number -> "lucide-circle"
                  number == @step.number -> "lucide-circle-dot"
                  true -> "lucide-circle"
                end
              } />
              {number}. {name}
            </li>
          </ol>
        </.card_content>
      </.card>

      <.card id="pull-requests">
        <.card_header>
          <.card_title class="text-lg">Pull requests ({length(@ticket.pulls)})</.card_title>
          <.card_description :if={@ticket.pulls == []}>
            No open pull request, and none merged in the last 90 days, has the number of this ticket.
          </.card_description>
          <.card_description :if={@ticket.pulls != []}>
            From the links in the tracker, the branch names, and the titles.
            <span :if={@ticket.place && @ticket.place.from == :pulls}>
              The slowest merged part is {Flow.text(@ticket.place)}.
            </span>
            <span :if={@ticket.fetched_at}>
              The clone was last fetched on {Calendar.strftime(
                @ticket.fetched_at,
                "%Y-%m-%d"
              )}.
            </span>
          </.card_description>
        </.card_header>
        <.card_content :if={@ticket.pulls != []}>
          <ul class="divide-y">
            <li
              :for={pull <- @ticket.pulls}
              data-pull={"#{pull.repository}##{pull.number}"}
              class="space-y-1 py-3 text-sm first:pt-0 last:pb-0"
            >
              <a href={pull.url} class="font-medium underline-offset-4 hover:underline">
                {pull.repository} #{pull.number} {pull.title}
              </a>
              <p class="flex flex-wrap items-center gap-x-2">
                <.pull_state state={pull.state} />
                <span :if={pull.reasons != []}>{Enum.join(pull.reasons, ", ")}</span>
                <.pull_signs signs={pull.signs} />
                <span :if={pull.base} class="text-muted-foreground">
                  {if pull.state == :merged, do: "merged into", else: "goes to"}
                  <code>{pull.base}</code>
                  · {if pull.state == :merged, do: "on", else: "last update"} {Calendar.strftime(
                    pull.at,
                    "%Y-%m-%d"
                  )}
                </span>
                <.badge :if={pull.place} variant="secondary" data-stage={pull.place.kind}>
                  now {Flow.text(pull.place)}
                </.badge>
              </p>
            </li>
          </ul>
        </.card_content>
      </.card>

      <.card id="local-work">
        <.card_header>
          <.card_title class="text-lg">Work on this computer</.card_title>
          <.card_description>
            <span :if={@ticket.work == []}>No worktree or branch has the number of this ticket.</span>
            <span :if={@ticket.work != []}>
              Compared with the merged pull requests, and with the branches of the server as this
              computer last fetched them{@ticket.fetched_at &&
                Calendar.strftime(@ticket.fetched_at, " on %Y-%m-%d")}.
            </span>
          </.card_description>
        </.card_header>
        <.card_content :if={@ticket.work != []}>
          <ul class="divide-y">
            <li :for={work <- @ticket.work} class="space-y-1 py-3 first:pt-0 last:pb-0">
              <.local_work work={[work]} />
              <p :if={work["branch"]} class="text-sm">Branch: <code>{work["branch"]}</code></p>
              <p :if={work["folder"]} class="text-sm">Folder: <code>{work["folder"]}</code></p>
            </li>
          </ul>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
