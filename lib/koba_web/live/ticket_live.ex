defmodule KobaWeb.TicketLive do
  use KobaWeb, :live_view

  import KobaWeb.RunLocation

  alias Koba.{Board, Cleanup, Flow, Observer, Work}
  alias Koba.Observer.One
  alias Koba.Work.{Scope, Worktree}

  # In seconds: after this time, the page reads its ticket by itself when it opens.
  @old 60

  # An observation gets old without an event, so the page reads its age again.
  @location_every :timer.seconds(30)

  @impl true
  def mount(%{"owner" => owner, "name" => name, "number" => number} = params, _session, socket) do
    # GitHub has 7, and Linear has APP-7.
    number = if number =~ ~r/\A\d+\z/, do: String.to_integer(number), else: number

    case find("#{owner}/#{name}", number) do
      {:ok, ticket} ->
        if connected?(socket) do
          Observer.subscribe()
          Cleanup.subscribe()
          Process.send_after(self(), :run_location, @location_every)
        end

        {:ok,
         socket
         |> assign(page_title: "#{name} #{number(ticket.number)}", reading: nil, read_error: nil)
         |> assign(location_read: 0, location_check: nil, location_checking?: false)
         |> put_ticket(ticket)
         |> KobaWeb.WorkHook.show_question()
         |> look()}

      {:error, text} ->
        text = String.trim("Ticket not found. #{text}")
        back = return_path(params["back"]) || ~p"/tickets"
        {:ok, socket |> put_flash(:error, text) |> push_navigate(to: back)}
    end
  end

  # A ticket that Koba does not know can be new. Its repository must be known.
  defp find(repository, number) do
    name = Observer.known(repository)

    with {:error, _} <- Board.ticket(name || repository, number) do
      if name do
        result = One.read(name, number)

        with {:error, _} <- Board.ticket(name, number),
             do: {:error, with({:error, reason} <- result, do: One.text(reason), else: (_ -> ""))}
      else
        {:error, ""}
      end
    end
  end

  defp put_ticket(socket, ticket) do
    socket
    |> assign(ticket: ticket, last: One.last(ticket.repository, ticket.number))
    |> KobaWeb.WorkHook.load_runs(ticket)
    |> put_proof()
  end

  # The file of `mise run checks:specs`, from the worktree or the clone (#40). A server has no folder.
  defp put_proof(%{assigns: %{ticket: ticket, runs: runs, work: work}} = socket) do
    proof = if(!work.server?, do: Koba.Specs.Proof.read(ticket.repository, runs))
    assign(socket, proof: proof)
  end

  # The page does not wait for the tracker or for the computer of the run.
  defp look(socket) do
    %{read_at: read_at} = socket.assigns.last
    old? = read_at == nil or DateTime.diff(DateTime.utc_now(), read_at) > @old

    cond do
      not connected?(socket) -> socket
      old? -> socket |> worktree() |> read(:page)
      true -> worktree(socket)
    end
  end

  # `who` is `:page`, or `:person` after a press of the button.
  defp read(socket, who) do
    %{repository: repository, number: number} = socket.assigns.ticket

    socket
    |> assign(reading: who, read_error: nil)
    |> start_async(:read, fn -> One.read(repository, number) end)
  end

  defp worktree(%{assigns: %{runs: [run | _], work: %{server?: false}}} = socket),
    do: start_async(socket, :worktree, fn -> Worktree.look(run) && :ok end)

  defp worktree(socket), do: socket

  @impl true
  def handle_event("read_now", _params, socket),
    do: {:noreply, socket |> worktree() |> read(:person)}

  # One click makes the draft of a ticket from a gap of the walkthrough (#45). A second click opens it.
  def handle_event("walkthrough-gap", %{"index" => index}, socket) do
    %{repository: repository, number: number} = socket.assigns.ticket
    walk = Koba.Walkthrough.Step.read(repository, number, socket.assigns.runs)

    with true <- socket.assigns.work.allowed?,
         {index, ""} <- Integer.parse(index),
         %{} = gap <- walk && Enum.at(walk.walkthrough.gaps, index),
         source = Koba.Walkthrough.Step.gap_source(repository, number, gap),
         {:ok, plan, _new} <- Koba.Planner.Source.draft(source) do
      {:noreply, push_navigate(socket, to: Koba.Planner.Source.path(plan))}
    else
      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}

      false ->
        text = "Koba does not know you, so it makes no draft"
        {:noreply, put_flash(socket, :error, KobaWeb.WorkHook.refusal(socket.assigns.work, text))}

      _ ->
        {:noreply, put_flash(socket, :error, "The walkthrough does not have this gap any more")}
    end
  end

  # One read-only check of the Rex location of the newest run (#146). It sends nothing to a pane.
  def handle_event("check-location", _params, %{assigns: %{location_checking?: true}} = socket),
    do: {:noreply, socket}

  # A server asks Rex nothing. See K38-AC13.
  def handle_event("check-location", _params, %{assigns: %{work: %{server?: true}}} = socket),
    do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  def handle_event("check-location", _params, socket) do
    case List.first(socket.assigns.runs) do
      nil ->
        {:noreply, socket}

      run ->
        {:noreply,
         socket
         |> assign(location_checking?: true)
         |> start_async(:location_check, fn -> Koba.Inspection.Live.check(run) end)}
    end
  end

  @impl true
  def handle_async(:read, result, socket) do
    # A read of the page itself says nothing about another read directly before it.
    error =
      case result do
        {:ok, {:error, reason}} when socket.assigns.reading == :person -> One.text(reason)
        _ -> nil
      end

    {:noreply, socket |> assign(reading: nil, read_error: error) |> again()}
  end

  # The run has the answer, and `Koba.Work` told each page.
  def handle_async(:worktree, _result, socket), do: {:noreply, socket}

  def handle_async(:location_check, {:ok, check}, socket),
    do: {:noreply, assign(socket, location_check: check, location_checking?: false)}

  def handle_async(:location_check, _exit, socket) do
    check = %{
      at: DateTime.utc_now(),
      state: :unknown,
      note: "The check had an error, so the location is not known.",
      session: "unknown",
      tab: "unknown",
      pane: "unknown",
      attempt: nil,
      text: nil
    }

    {:noreply, assign(socket, location_check: check, location_checking?: false)}
  end

  @impl true
  def handle_info(event, socket) when event in [:observed, :cleanup_observed],
    do: {:noreply, again(socket)}

  def handle_info(:run_location, socket) do
    Process.send_after(self(), :run_location, @location_every)
    {:noreply, update(socket, :location_read, &(&1 + 1))}
  end

  def handle_info(_event, socket), do: {:noreply, socket}

  defp again(socket) do
    %{repository: repository, number: number} = socket.assigns.ticket

    case Board.ticket(repository, number) do
      {:ok, ticket} -> put_ticket(socket, ticket)
      _ -> socket
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    # Only a list in Koba is a target. The links of the evidence keep it.
    back = return_path(params["back"])
    base = ticket_path(socket.assigns.ticket, back)
    {:noreply, socket |> assign(back: back) |> KobaWeb.Timeline.load(params, base)}
  end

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

    ticket = Board.with_agent(assigns.ticket, assigns.work)
    finding = ticket.finding
    run = List.first(assigns.runs)
    # A ticket that is done has no agent, also when it opened again: its run stays ended.
    history? =
      run != nil and
        ((assigns.ticket.finding.state == :done and finding.state == :done) or
           run.ticket_closed_at != nil)

    gone? =
      run != nil and not history? and run.worktree == "gone" and
        run.state not in ~w(starting working)

    callout = if(!gone? and !history?, do: asking || early(assigns.runs, assigns.story))

    assigns =
      assign(assigns,
        # Not a new `ticket`: LiveView would compare it with the saved one, and not with the last
        # one on the page.
        finding: finding,
        location: if(run = List.first(assigns.runs), do: Koba.Inspection.Location.read(run)),
        # The text file of the walkthrough, from the worktree or the clone (#45).
        walk:
          if(!assigns.work.server?,
            do:
              Koba.Walkthrough.Step.read(
                assigns.ticket.repository,
                assigns.ticket.number,
                assigns.runs
              )
          ),
        open_pulls:
          if(finding.rule == "issue_closed",
            do: Enum.filter(assigns.ticket.pulls, &(&1.state in [:open, :stuck, :draft])),
            else: []
          ),
        step: Work.step(assigns.work.active, assigns.ticket),
        asking: asking,
        # The page shows a question also when Koba still works on the steps before it.
        callout: callout,
        owner_test?: owner_test?(%{assigns.ticket | finding: finding}, callout, active),
        history?: history?,
        gone?: gone?,
        closed?: assigns.ticket.finding.rule == "issue_closed",
        open_criteria:
          if(finding.state == :run_ended_ticket_open, do: Scope.open(active, assigns.ticket)),
        # Then the steps are in the card of the agent. A closed ticket is at step 20, also when its
        # agent stopped before.
        steps?: assigns.story != nil and not history?,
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
          <KobaWeb.ReleaseComponents.first_release
            repository={@ticket.repository}
            number={@ticket.number}
          />
          <KobaWeb.CycleComponents.omitted_comments omitted={Map.get(@ticket, :omitted)} />
          <KobaWeb.PeopleComponents.tracker_lines ticket={@ticket} />
        </div>
        <div id="ticket-actions" class="flex items-center gap-2">
          <.work_button
            :if={!@owner_test? and !@decides? and !@gone? and !(@closed? and @history?)}
            ticket={@ticket}
            work={@work}
          />
          <a href={@ticket.url} class={button_variant(%{variant: "outline", size: "sm"})}>
            Open the issue <.lucide name="lucide-external-link" class="ml-2" />
          </a>
          <%!-- An agent cannot do the test of the owner, so this button is not the first one (#75). --%>
          <.work_button
            :if={@owner_test? and !@decides? and !@gone? and !(@closed? and @history?)}
            ticket={@ticket}
            work={@work}
            label="Start an agent"
          />
        </div>
      </div>

      <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
        <.button
          id="read-now"
          size="sm"
          variant="outline"
          class="gap-1.5"
          phx-click="read_now"
          disabled={@reading != nil}
        >
          <.lucide
            name="lucide-refresh-cw"
            class={@reading && "motion-safe:animate-spin"}
          /> Read now
        </.button>
        <p id="last-read" class="text-sm text-muted-foreground" role="status">
          {if @reading,
            do: "Koba reads this ticket now.",
            else: "Last read: #{read_time(@last.read_at)}"}
        </p>
        <p
          :if={@read_error || @last.problem}
          id="read-error"
          role="alert"
          class="w-full text-sm wrap-anywhere text-red-700 dark:text-red-400"
        >
          {@read_error || "The last read failed: #{@last.problem}. The state is from the read before."}
        </p>
      </div>

      <.closed_with_pulls tickets={
        if @open_pulls == [], do: [], else: [%{@ticket | pulls: @open_pulls}]
      } />

      <.no_work_here :if={@work.server?} />

      <.owner_test
        :if={@owner_test?}
        ticket={%{@ticket | finding: @finding}}
        asking={@callout}
        run={Koba.Work.of(@work.active, @ticket)}
        work={@work}
      />
      <.decision :if={@callout && !only_test?(@callout)} asking={@callout} work={@work} />

      <KobaWeb.Timeline.evidence page={@timeline} rows={@streams.results} finding={@finding} />

      <.card :if={@runs != []} id="agent">
        <.card_header>
          <.card_title class="text-lg">
            {if @history?, do: "History of the agents", else: "Agent"}
          </.card_title>
          <.card_description :if={@history?}>
            {if @finding.state == :done,
              do: "The ticket is done, so no agent works on it.",
              else:
                "The ticket closed and opened again. The old agent stays ended, and you can start a new one."}
          </.card_description>
          <.card_description :if={!@history?}>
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
        <.card_content :if={@history?}>
          <.run_history runs={@runs} story={@story} messages={@messages} />
        </.card_content>
        <.card_content :if={!@history?} class="space-y-6">
          <.worktree_state
            :if={hd(@runs).state not in ~w(starting working)}
            run={hd(@runs)}
            work={@work}
          />
          <.open_criteria :if={@open_criteria} criteria={@open_criteria} story={@story} />
          <.story_run
            :if={@story}
            run={hd(@runs)}
            story={@story}
            work={@work}
            asking={@asking}
            messages={@messages}
          />
          <.work_run
            :if={!@story}
            run={hd(@runs)}
            work={@work}
            asking={@asking}
            messages={@messages}
          />
          <KobaWeb.WorkflowComponents.check_graph run={hd(@runs)} />
          <KobaWeb.RecoveryComponents.recovery run={hd(@runs)} />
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

      <.run_location
        :if={@location}
        location={@location}
        check={@location_check}
        checking?={@location_checking?}
        live?={!@work.server?}
      />

      <KobaWeb.WalkthroughComponents.walkthrough
        :if={@walk}
        walk={@walk}
        repository={@ticket.repository}
        act?={@work.allowed?}
      />

      <KobaWeb.ProofComponents.spec_proof :if={@proof} proof={@proof} />

      <KobaWeb.ComputerStepsComponents.ticket_steps
        :if={@ticket}
        repository={@ticket.repository}
        number={to_string(@ticket.number)}
      />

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
