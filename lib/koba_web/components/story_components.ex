defmodule KobaWeb.StoryComponents do
  @moduledoc """
  The card of a run with steps: what works now, and what each step did and decided. `KobaWeb.WorkHook`
  handles the events. See `docs/specs/k23-steps-to-the-end.md`.
  """
  use Phoenix.Component
  use SaladUI

  import KobaWeb.CoreComponents, only: [lucide: 1, local_time: 1]

  import KobaWeb.WorkComponents,
    only: [
      work_state: 1,
      agent_message: 1,
      no_checks: 1,
      agent_events: 1,
      terminal: 1,
      step_options: 1,
      message_field: 1,
      message_state: 1,
      owner_words: 1
    ]

  alias Koba.RunsReview.Usage
  alias Koba.Work
  alias Koba.Work.Runner
  alias Phoenix.LiveView.JS

  @blue "text-blue-600 dark:text-blue-400"
  @amber "text-amber-700 dark:text-amber-400"
  @green "text-emerald-700 dark:text-emerald-400"
  @red "text-red-700 dark:text-red-400"
  @grey "text-muted-foreground"

  # The words, the icon, and the color of a step. The words also say it without the color.
  @states %{
    "starting" => {"starts", "lucide-loader-circle motion-safe:animate-spin", @blue},
    "working" => {"works now", "lucide-loader-circle motion-safe:animate-spin", @blue},
    "queued" => {"in the queue", "lucide-clock", @blue},
    "waits" => {"waits for another person", "lucide-clock", @amber},
    "paused" => {"paused", "lucide-circle-pause", @grey},
    "done" => {"done", "lucide-circle-check", @green},
    "answered" => {"you answered", "lucide-circle-check", @green},
    "nothing_to_do" => {"nothing to do", "lucide-circle-check", @green},
    "changes_needed" => {"found defects", "lucide-circle-x", @amber},
    "returned" => {"sent back", "lucide-circle-x", @amber},
    "base" => {"needs the newest main branch", "lucide-circle-x", @amber},
    "handed_over" => {"given to Claude", "lucide-bot", @grey},
    "switched" => {"given to another profile", "lucide-repeat", @grey},
    "failed" => {"error", "lucide-circle-x", @red},
    "stopped" => {"stopped", "lucide-circle-stop", @grey},
    "not_needed" => {"not needed", "lucide-circle-minus", @grey}
  }

  @conditions %{
    "control" => "Each control file is in the plan, or you permitted it",
    "criteria" => "Each criterion has evidence",
    # Step 9 runs the tests of the changed code. The release runs the complete check.
    "checks" => "The related tests passed on this commit",
    "closes" => "No commit closes the ticket before its last proof",
    "clean" => "All changes are in the commit",
    "review" => "The review has no open finding",
    "scope" => "All files are in the plan",
    "data" => "No data is lost without a way back",
    "results" => "You accepted each result that no test can prove"
  }

  @doc "What Koba does with the ticket, and how to help it. A question has its own callout above this."
  attr :run, :map, required: true
  attr :story, :map, required: true
  attr :work, :map, required: true
  attr :asking, :map, default: nil
  attr :messages, :list, default: []

  def story_run(assigns) do
    %{run: run, story: story} = assigns
    questions = if run.state in ~w(starting working), do: [], else: story.questions
    tab? = run.place == "rex" and run.session != nil and story.tab != nil

    assigns =
      assign(assigns,
        phase: Work.phase(run, questions),
        until: run.state in ~w(starting working) && story.questions != [] && story.needed_step,
        shown: Enum.reject(story.steps, &(&1.state in ~w(before later))),
        before: Enum.filter(story.steps, &(&1.state == "before")),
        later: Enum.filter(story.steps, &(&1.state == "later")),
        # The terminal asks, so its callout has this button, also when a question is open.
        app?: tab? and run.state != "asks",
        gone?: run.worktree == "gone",
        # A message without a step goes to the session of the agent that works now (#157).
        live?: live_agent?(run, story.current),
        program?: match?(%{kind: "program", state: "working"}, story.current),
        others: Enum.reject(run.tabs || [], &(&1["state"] == "closed")),
        tabs?: run.place == "rex" and run.session != nil,
        # The words that the agent did not get must be on the page without a click.
        words: Work.Messages.words(run, assigns.messages)
      )

    ~H"""
    <div id={"run-" <> @run.id} class="space-y-5">
      <div
        :if={@phase != :decision}
        id="agent-state"
        role="status"
        tabindex="-1"
        class="flex flex-wrap items-center gap-x-3 gap-y-1 rounded-md outline-offset-4"
      >
        <.work_state run={@run} asking={@asking} />
        <span class="text-sm">{sentence(state(@run, @phase), @until)}</span>
      </div>

      <.alert
        :if={@run.held == "correction" && @run.queued_at && !@run.finished_at && !@run.pause}
        id="run-held"
      >
        <.lucide name="lucide-clock" />
        <.alert_title>This run waits for a correction</.alert_title>
        <.alert_description class="space-y-3">
          <p class="wrap-anywhere">
            The review of the runs found a cause that makes this run wrong. Koba continues the run by
            itself when the correction is done. The text below names the ticket of the correction.
          </p>
          <.button
            :if={@work.allowed?}
            id="continue-held"
            size="sm"
            variant="outline"
            phx-click="work-continue-held"
            phx-value-id={@run.id}
            phx-disable-with="Continues…"
          >
            <.lucide name="lucide-play" class="mr-2" /> Continue without the correction
          </.button>
        </.alert_description>
      </.alert>

      <.alert :if={@run.pause && !@run.finished_at} id="run-paused">
        <.lucide name="lucide-circle-pause" />
        <.alert_title>
          {cond do
            @run.pause_by == "aside" -> "This ticket is set aside"
            @run.pause == "pausing" -> "This agent pauses"
            true -> "This agent is paused"
          end}
        </.alert_title>
        <.alert_description class="space-y-3">
          <p class="wrap-anywhere">{Work.Pause.text(@run)}</p>
          <form
            :if={@run.pause_by != "aside" and @work.allowed?}
            id={"continue-" <> @run.id}
            phx-submit="work-continue"
            class="space-y-2"
          >
            <input type="hidden" name="run" value={@run.id} />
            <label class="block space-y-1 text-sm">
              <span class="font-medium">A message for the agent (not necessary)</span>
              <.textarea id={"continue-text-" <> @run.id} name="text" value="" rows="2" />
            </label>
            <.button type="submit" size="sm" phx-disable-with="Continues…">
              <.lucide name="lucide-play" class="mr-2" /> Continue
            </.button>
          </form>
          <.button
            :if={@run.pause_by == "aside" and @work.allowed?}
            id="bring-back"
            size="sm"
            phx-click="work-back"
            phx-value-repository={@run.repository}
            phx-value-number={@run.number}
          >
            <.lucide name="lucide-undo-2" class="mr-2" /> Bring back
          </.button>
        </.alert_description>
      </.alert>

      <.alert :if={@story.current && Runner.unanswered?(@story.current)} id="rex-silent">
        <.lucide name="lucide-unplug" />
        <.alert_title>Rex does not answer</.alert_title>
        <.alert_description>
          Koba does not know what step {@run.step} does now. It asks Rex again by itself, and goes on when
          Rex is back. If this stays, look at the Rex server on {@run.server || "this computer"}.
        </.alert_description>
      </.alert>

      <.no_checks
        :if={@run.unchecked && @phase not in [:done, :open] && (@run.step || 1) < 12}
        id="no-checks"
      />

      <%!-- What the ticket added and removed. See `docs/specs/k88-look-for-what-can-go.md`. --%>
      <div id="ticket-lines" class="space-y-1 text-sm wrap-anywhere">
        <p>
          <span class="font-medium">Lines of this ticket:</span>
          <span :if={@story.lines == nil} data-lines="none">Not counted</span>
          <span
            :for={group <- Koba.Work.Lines.groups()}
            :if={@story.lines}
            data-lines={group}
            class="mr-3"
          >
            {group}
            <span class="text-emerald-700 dark:text-emerald-400">+{@story.lines[group].added}</span>
            <span class="text-red-700 dark:text-red-400">-{@story.lines[group].removed}</span>
          </span>
        </p>
        <p :if={Koba.Work.Lines.large(@story.lines) != [] or @story.growth} data-growth>
          <span class="font-medium">The reason of the growth, from the review:</span>
          {@story.growth || "The review gave no reason yet."}
        </p>
      </div>
      <section
        :if={@run.step && @phase not in [:done, :open]}
        id="current-step"
        aria-label="Current step"
        class="space-y-2 rounded-xl border bg-muted/40 p-4"
      >
        <h3 data-agent-step={@run.step} class="text-xl font-semibold tracking-tight">
          {Koba.Work.StepsList.place_text(@run)}
        </h3>
        <p :if={@story.current} class="text-sm text-muted-foreground">
          {who(@story.current, @run)}
        </p>
        <p :if={@phase == :decision && @story.needed_step} class="text-sm text-muted-foreground">
          Koba waits for your answer before step {@story.needed_step}.
        </p>
        <.progress value={@run.step * 5} class="h-2" aria-label="Steps" />
        <div
          :if={@run.state == "working" && @run.events != [] && live?(@run, @story.current)}
          id="live-events"
          class="pt-1"
        >
          <.agent_events run={@run} last={3} />
        </div>
      </section>

      <.agent_message
        :if={@run.message && @run.state != "asks" && @phase != :decision}
        run={@run}
        phase={@phase}
        open?={false}
      />

      <.button
        :if={@phase in [:failed, :stopped, :ended, :interrupted] and @work.allowed? and !@gone?}
        id="go-on"
        phx-click="work-say"
        phx-value-run={@run.id}
      >
        <.lucide name="lucide-arrow-right" class="mr-2" /> Go on
      </.button>

      <section :if={@shown != []} aria-labelledby="run-steps-title" class="space-y-3">
        <h3 id="run-steps-title" class="text-sm font-semibold">What each step did and decided</h3>
        <ol id="run-steps" class="space-y-4">
          <.step
            :for={step <- @shown}
            :key={step.number}
            step={step}
            current={@run.step}
            run={@run}
            works={works(step, @story, @work)}
            tab={open_tab(step, @work)}
            allowed={@work.allowed? and !@gone?}
          />
        </ol>
        <p :if={@later != []} id="later-steps" class="text-sm text-muted-foreground">
          <span class="font-medium">Later:</span> {names(@later)}
        </p>
        <p :if={@before != []} id="earlier-steps" class="text-sm text-muted-foreground">
          <span class="font-medium">Not in this run:</span> {names(@before)}
        </p>
      </section>

      <.terminal
        run={@run}
        work={@work}
        terminal?={@run.state != "asks" and @run.block != nil}
        app?={@app?}
      />

      <section
        :if={@others != [] or @tabs? or @run.tabs_problem}
        id="other-tabs"
        aria-labelledby="other-tabs-title"
        class="space-y-2"
      >
        <h3 id="other-tabs-title" class="text-sm font-semibold">Tabs and servers of this ticket</h3>
        <ul :if={@others != []} class="divide-y text-sm">
          <li
            :for={tab <- @others}
            id={"other-tab-" <> tab["name"]}
            data-tab-state={tab["state"]}
            class="flex flex-wrap items-center gap-x-3 gap-y-1 py-1.5"
          >
            <code class="font-medium">{tab["name"]}</code>
            <span class="text-muted-foreground">{tab_state(tab)}</span>
            <.button
              :if={tab["kind"] == "rex" and @work.allowed?}
              variant="outline"
              size="sm"
              phx-click="work-tab-show"
              phx-value-id={@run.id}
              phx-value-name={tab["name"]}
            >
              <.lucide name="lucide-app-window" class="mr-2" /> Open
            </.button>
            <.button
              :if={tab["state"] in ~w(works not_known) and @work.allowed?}
              variant="outline"
              size="sm"
              phx-click="work-tab-stop"
              phx-value-id={@run.id}
              phx-value-name={tab["name"]}
              data-confirm={"Stop the tab #{tab["name"]}? Its command ends."}
            >
              <.lucide name="lucide-circle-stop" class="mr-2" /> Stop
            </.button>
          </li>
        </ul>
        <p
          :if={@run.tabs_problem}
          id="tabs-problem"
          role="alert"
          class={"text-sm wrap-anywhere #{red()}"}
        >
          {@run.tabs_problem}
        </p>
        <.button
          :if={@work.allowed? and (@others != [] or @tabs?)}
          id="close-tabs"
          variant="outline"
          size="sm"
          phx-click="work-tabs-close"
          phx-value-id={@run.id}
          data-confirm="Close the tabs and the servers that Koba opened for this ticket? Your own tabs stay."
        >
          <.lucide name="lucide-panel-top-close" class="mr-2" /> Close the tabs
        </.button>
      </section>

      <.message_state run={@run} messages={@messages} />

      <details
        :if={@work.allowed? and !@gone?}
        id={"actions-" <> @run.id <> if(@words != "", do: "-again", else: "")}
        open={@words != ""}
        phx-mounted={JS.ignore_attributes("open")}
      >
        <summary class="cursor-pointer text-sm">Write to Koba, or start a step again</summary>
        <form id={"say-" <> @run.id} phx-submit="work-say" class="mt-3 space-y-3">
          <input type="hidden" name="run" value={@run.id} />
          <.message_field run={@run} messages={@messages} />
          <p :if={@live?} id={"live-" <> @run.id} class="text-xs text-muted-foreground">
            The agent works now. A message without a step goes to it at once, and it reads it after its
            present command.
          </p>
          <label :if={@live?} class="flex items-center gap-2 text-sm">
            <input type="checkbox" name="interrupt" value="true" class="size-4 rounded border-input" />
            <span>Interrupt the command that the agent does now</span>
          </label>
          <p :if={@program?} id={"program-" <> @run.id} class="text-xs text-muted-foreground">
            This step is a program and takes no message. You can start a step again.
          </p>
          <label class="block w-72 max-w-full space-y-1 text-sm">
            <span class="font-medium">Start this step again</span>
            <select
              name="step"
              aria-describedby={"again-" <> @run.id}
              class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
            >
              <option value="">No, only send the message</option>
              <.step_options />
            </select>
          </label>
          <p id={"again-" <> @run.id} class="text-xs text-muted-foreground">
            Koba then does this step and all later steps again, without their earlier results.
          </p>
          <.button type="submit" size="sm" phx-disable-with="Sending…">Send</.button>
        </form>
      </details>

      <details id={"events-" <> @run.id} phx-mounted={JS.ignore_attributes("open")}>
        <summary class="cursor-pointer text-sm">What the agent did</summary>
        <div class="mt-3 space-y-3">
          <.owner_words run={@run} messages={@messages} />
          <p class="text-sm wrap-anywhere text-muted-foreground">
            <span :if={@run.place == "headless"}>Headless on this computer</span>
            <span :if={@run.place == "rex"}>
              Rex session <code>{Work.label(@run)}</code> on {@run.server || "this computer"}
            </span>
            · <code>{@run.folder}</code>
            · started {local_time(@run.started_at)}
            <span :for={text <- List.wrap(Usage.run_text(@run))} data-run-use>· {text}</span>
          </p>
          <.agent_events
            run={@run}
            conversation={
              @story.current && @story.current.kind in ~w(claude fix) && @story.current.id
            }
          />
        </div>
      </details>

      <div class="flex flex-wrap items-start gap-2">
        <.button
          :if={!@run.finished_at and !@run.pause and @work.allowed? and @phase not in [:done, :open]}
          id="pause-agent"
          variant="outline"
          size="sm"
          phx-click="work-pause"
          phx-value-id={@run.id}
        >
          <.lucide name="lucide-circle-pause" class="mr-2" /> Pause
        </.button>
        <.button
          :if={!@run.finished_at and @work.allowed?}
          variant="outline"
          size="sm"
          phx-click="work-stop"
          phx-value-id={@run.id}
        >
          <.lucide name="lucide-circle-stop" class="mr-2" />
          {if @phase in [:done, :open], do: "Close this agent", else: "Stop the agent"}
        </.button>
      </div>

      <details
        :if={
          !@run.finished_at and @run.pause_by != "aside" and @work.allowed? and
            @phase not in [:done, :open]
        }
        id={"aside-" <> @run.id}
        phx-mounted={JS.ignore_attributes("open")}
      >
        <summary class="cursor-pointer text-sm">Set this ticket aside</summary>
        <form id={"aside-form-" <> @run.id} phx-submit="work-aside" class="mt-3 space-y-2">
          <input type="hidden" name="repository" value={@run.repository} />
          <input type="hidden" name="number" value={@run.number} />
          <label class="block space-y-1 text-sm">
            <span class="font-medium">Why</span>
            <.input
              id={"aside-why-" <> @run.id}
              type="text"
              name="why"
              value=""
              maxlength="300"
              required
            />
          </label>
          <p class="text-xs text-muted-foreground">
            Koba pauses this ticket and takes it out of the queue, so the next ticket starts. Its worktree
            stays.
          </p>
          <.button type="submit" variant="outline" size="sm" phx-disable-with="Sets aside…">
            <.lucide name="lucide-archive" class="mr-2" /> Set aside
          </.button>
        </form>
      </details>
    </div>
    """
  end

  @doc """
  The runs of a ticket that has no agent now, because the ticket closed. `story` has the steps of the first one.
  """
  attr :runs, :list, required: true
  attr :story, :map, default: nil
  attr :messages, :list, default: []

  def run_history(assigns) do
    ~H"""
    <ul id="agent-history" class="divide-y text-sm">
      <li :for={{run, index} <- Enum.with_index(@runs)} data-run={run.id} class="py-2">
        <details id={"history-" <> run.id} phx-mounted={JS.ignore_attributes("open")}>
          <summary class="cursor-pointer">
            <span class="inline-flex flex-wrap gap-x-3 align-middle">
              <.work_state run={run} />
              <span class="text-muted-foreground">{local_time(run.started_at)}</span>
            </span>
          </summary>
          <div class="mt-2 space-y-3 pl-4">
            <p :if={run.ticket_closed_at} class="text-muted-foreground">
              The ticket closed on {local_time(run.ticket_closed_at)}.
            </p>
            <p class="wrap-anywhere text-muted-foreground">
              Last step: {run.step || "none"} · <code>{run.folder}</code>
            </p>
            <div :if={run.message} data-history-message class="max-h-96 overflow-y-auto">
              {KobaWeb.Markdown.html(run.message)}
            </div>
            <.owner_words :if={index == 0} run={run} messages={@messages} />
            <ul :if={index == 0 and @story != nil} class="space-y-1">
              <li :for={step <- @story.steps} :if={step.tries != []} class="wrap-anywhere">
                <span class="font-medium">{step.number}. {step.name}:</span>
                {step |> state() |> elem(0)}
                <span :if={step.summary} class="text-muted-foreground">
                  {KobaWeb.Markdown.plain(step.summary)}
                </span>
              </li>
            </ul>
          </div>
        </details>
      </li>
    </ul>
    """
  end

  @doc "What the ticket still needs after the last step of its run."
  attr :criteria, :list, required: true
  attr :story, :map, default: nil

  def open_criteria(assigns) do
    look =
      assigns.story && Enum.find_value(assigns.story.steps, &(&1.number == 19 && &1.summary))

    assigns = assign(assigns, :look, look)

    ~H"""
    <section
      id="open-criteria"
      aria-labelledby="open-criteria-title"
      class="space-y-3 rounded-xl border border-amber-300 p-4 dark:border-amber-800"
    >
      <h3 id="open-criteria-title" class="text-base font-semibold">
        {if length(@criteria) == 1,
          do: "1 criterion is open",
          else: "#{length(@criteria)} criteria are open"}
      </h3>
      <ul class="space-y-3 text-sm">
        <li
          :for={criterion <- @criteria}
          data-open-criterion={criterion["id"]}
          class="flex gap-2 wrap-anywhere"
        >
          <.lucide name="lucide-circle-dashed" class={"mt-0.5 shrink-0 #{amber()}"} />
          <div class="min-w-0">
            <p>{KobaWeb.Markdown.plain(criterion["text"])}</p>
            <p class="text-muted-foreground">{criterion["reason"]}.</p>
          </div>
        </li>
      </ul>
      <p :if={@look} id="last-look" class="text-sm wrap-anywhere">
        <span class="font-medium">Step 19 said:</span> {KobaWeb.Markdown.plain(@look)}
      </p>
    </section>
    """
  end

  defp amber, do: @amber
  defp red, do: @red

  # An agent of a step that works takes a message in its session.
  defp live_agent?(%{pause: nil, finished_at: nil}, %{kind: kind, state: state})
       when kind in ~w(claude fix) and state in ~w(starting working),
       do: true

  defp live_agent?(_run, _attempt), do: false

  defp tab_state(%{"state" => "works"}), do: "works"
  defp tab_state(%{"state" => "ended"}), do: "its command ended"
  defp tab_state(_tab), do: "Koba does not know its state"

  # Who did the step, its time, its cost, and what pays for it, as the sum of all tries. A program has no
  # model, and an old try of an agent has no cost and no payment that Koba knows.
  defp facts(%{tries: []}), do: nil

  defp facts(step) do
    tries = Enum.map(step.tries, &elem(&1, 1))
    agents = Enum.filter(tries, &(&1.kind in ~w(claude fix)))
    now = DateTime.utc_now()

    seconds =
      for try <- tries, try.kind != "owner", reduce: 0 do
        sum -> sum + max(DateTime.diff(try.finished_at || now, try.started_at), 0)
      end

    [
      doer(tries),
      if(seconds > 0, do: "worked #{duration(seconds)}"),
      # One function decides this text: a subscription shows tokens, and never money (#168).
      agents |> Usage.parts() |> Usage.cost_text(),
      if(length(tries) > 1, do: "#{length(tries)} tries"),
      if(step.waited > 0, do: "waited #{duration(step.waited)} for a person")
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp doer(tries) do
    kinds = tries |> Enum.map(& &1.kind) |> Enum.uniq()

    cond do
      kinds == ["program"] -> "A program"
      kinds == ["owner"] -> "You"
      "program" in kinds and Enum.any?(kinds, &(&1 in ~w(claude fix))) -> "A program and an agent"
      true -> "An agent"
    end
  end

  defp duration(seconds) when seconds >= 3600,
    do: "#{div(seconds, 3600)} h #{div(rem(seconds, 3600), 60)} min"

  defp duration(seconds) when seconds >= 60, do: "#{div(seconds, 60)} min"
  defp duration(seconds), do: "#{seconds} s"

  # The line `program` is the end of a program. When it waits for a person, a headless attempt still
  # has the state `working`, and the program looks again later.
  defp live?(run, %{kind: "program", state: "working"}),
    do: List.last(run.events)["event"] != "program"

  defp live?(_run, attempt), do: attempt != nil and attempt.kind in ~w(claude fix)

  # Without its worktree, the page offers no "Go on".
  defp state(%{worktree: "gone"}, phase) when phase not in [:done, :open, :works],
    do: :gone

  # The pause of one run is not the pause of the queue.
  defp state(_run, :paused), do: :run_paused
  defp state(_run, phase) when phase in [:pausing, :set_aside, :ending], do: phase
  defp state(run, phase), do: Work.wait(run) || phase

  defp sentence(:works, step) when is_integer(step),
    do: "Koba goes on without your answer until step #{step}."

  defp sentence(:works, _), do: "You have nothing to do."
  defp sentence(:queued, _), do: "Koba starts this step by itself. You have nothing to do."

  defp sentence(:paused, _),
    do: "The queue is paused. Koba goes on when you start it on the page Agents."

  defp sentence(:run_paused, _), do: "This agent is paused. Nothing of it works."
  defp sentence(:pausing, _), do: "Koba ends the programs of this step now."
  defp sentence(:set_aside, _), do: "This ticket is set aside. Nothing of it works."
  defp sentence(:ending, _), do: "The agent gave its result. Koba ends its commands."

  defp sentence(:done, _),
    do: "All steps are done, and each criterion has a proof. You can close the issue."

  defp sentence(:open, _), do: "All steps ended. The ticket is still open."
  defp sentence(:gone, _), do: "The agent stopped, and it cannot go on."
  defp sentence(:failed, _), do: "A step has an error. Go on to try it again."
  defp sentence(:stopped, _), do: "You stopped the agent. Its worktree is still there."
  defp sentence(_, _), do: "The agent stopped. Go on to continue."

  defp who(attempt, run) do
    since = "since #{clock(attempt.started_at)}"

    case attempt do
      %{state: "waits", kind: "owner"} ->
        "Only you can do this step."

      %{state: "waits"} ->
        "Koba waits for another person, and looks again by itself."

      %{kind: "program"} ->
        "A program does this step, #{since}."

      %{kind: "fix"} ->
        "The program of this step failed. Claude corrects the cause, #{since}."

      _ when run.state == "asks" ->
        "The terminal has a question before Claude can start."

      _ ->
        "Claude does this step, #{since}."
    end
  end

  defp from(%{closed_by: "api"}), do: "From the API"
  defp from(_question), do: "You"

  # The name of the tab of the step that works now. Then its state is a button.
  defp works(%{number: number}, %{current: %{step: number, id: id, state: state}} = story, work)
       when state in ~w(starting working) do
    with {label, %{id: ^id}} when work.allowed? <- story.tab, do: label, else: (_ -> nil)
  end

  defp works(_step, _story, _work), do: nil

  # The name of the newest tab of a step, when Rex still has it.
  defp open_tab(%{tab: {label, attempt}}, %{allowed?: true, tabs: %{} = tabs}) do
    if attempt.window in tabs.open and attempt.block not in tabs.closed, do: label
  end

  defp open_tab(_step, _work), do: nil

  attr :step, :map, required: true
  attr :current, :integer, required: true
  attr :run, :map, required: true
  attr :works, :string, required: true
  attr :tab, :string, required: true
  attr :allowed, :boolean, default: false

  defp step(assigns) do
    step = assigns.step
    {name, icon, color} = state(step)
    {first, more} = Enum.split(step.decisions, 3)

    assigns =
      assign(assigns,
        id: "run-step-#{step.number}",
        name: name,
        icon: icon,
        color: color,
        first: first,
        more: more,
        facts: facts(step),
        handoff: (step.attempt && step.attempt.handoff) || %{},
        proof: proof(step.attempt)
      )

    ~H"""
    <li
      id={@id}
      data-step-state={@step.state}
      aria-current={@step.number == @current && "step"}
      class="flex gap-3"
    >
      <.lucide name={@icon} class={"mt-0.5 size-5 shrink-0 #{@color}"} />
      <div class="min-w-0 flex-1 space-y-1.5 text-sm">
        <p class="flex flex-wrap items-baseline gap-x-2">
          <span class={["font-medium", @step.state == "not_needed" && "text-muted-foreground"]}>
            {@step.number}. {@step.name}
          </span>
          <.button
            :if={@works}
            variant="link"
            data-works-now
            class={"h-auto p-0 text-xs underline #{@color}"}
            aria-label={"#{@name}, open #{@works} in the Rex app"}
            phx-click="work-show"
            phx-value-id={@run.id}
          >
            {@name}
          </.button>
          <span :if={!@works} class={["text-xs font-medium", @color]}>{@name}</span>
          <span :if={model(@step.attempt)} data-model class="text-xs text-muted-foreground">
            {model(@step.attempt)}
          </span>
          <.button
            :if={@tab}
            id={@id <> "-tab"}
            variant="ghost"
            size="icon"
            class="-my-1 size-7 self-center text-muted-foreground"
            aria-label={"Open #{@tab} in the Rex app"}
            title={"Open #{@tab} in the Rex app"}
            phx-click="work-show"
            phx-value-id={@run.id}
            phx-value-step={@step.number}
          >
            <.lucide name="lucide-app-window" />
          </.button>
        </p>
        <p :if={@facts} data-step-facts class="text-xs text-muted-foreground">{@facts}</p>
        <%!-- A summary has at most 400 bytes, so only a long error is cut. --%>
        <p
          :if={@step.summary}
          data-summary
          class={["wrap-anywhere", String.length(@step.summary) > 400 && "line-clamp-3"]}
        >
          {KobaWeb.Markdown.plain(@step.summary)}
        </p>
        <div :if={@step.decisions != [] or @step.answers != []} class="border-l-2 pl-3">
          <p class="text-xs font-medium text-muted-foreground">Decided</p>
          <ul data-decisions class="space-y-1">
            <li :for={decision <- @first} class="wrap-anywhere">
              <span class={decision.state == "reversed" && "line-through"}>{decision.text}</span>
              <span :if={decision.state == "reversed"} data-reversed class={["font-medium", amber()]}>
                reversed
              </span>
              <span :if={decision.state == "owner"} class="font-medium">your decision</span>
            </li>
            <li :for={question <- @step.answers} class="wrap-anywhere">
              {question.parts["question"]}
              <span class="font-medium">{from(question)}: {question.answer}</span>
            </li>
          </ul>
        </div>
        <p :if={@proof} data-proof class="flex items-start gap-1.5 wrap-anywhere">
          <.lucide
            name={if @proof.missing == 0, do: "lucide-check", else: "lucide-circle-x"}
            class="mt-0.5 shrink-0"
          />
          <span>
            Proof for commit <code>{@proof.commit}</code>: {conditions(@proof)}
          </span>
        </p>
        <details
          :if={more?(@step, @handoff, @proof)}
          id={@id <> "-more"}
          phx-mounted={JS.ignore_attributes("open")}
        >
          <summary class="cursor-pointer text-xs text-muted-foreground">
            {more(length(@more))}
          </summary>
          <div class="mt-2 space-y-3 text-xs wrap-anywhere">
            <ul :if={@step.decisions != []} class="space-y-2">
              <li :for={decision <- @step.decisions} id={"decision-#{decision.id}"}>
                <p class="font-medium">
                  {decision.text}
                  <span :if={decision.state == "reversed"} class={amber()}>(reversed)</span>
                </p>
                <p :if={decision.reason}>Why: {decision.reason}</p>
                <p :if={decision.options != []}>
                  Other options: {Enum.join(decision.options, "; ")}
                </p>
                <p :if={decision.evidence != []}>Evidence: {Enum.join(decision.evidence, ", ")}</p>
                <details
                  :if={@allowed and decision.state not in ~w(reversed owner)}
                  id={"reverse-#{decision.id}"}
                  phx-mounted={JS.ignore_attributes("open")}
                  class="mt-1"
                >
                  <summary class="cursor-pointer underline">Reverse this decision</summary>
                  <form
                    id={"reverse-form-#{decision.id}"}
                    phx-submit="work-reverse"
                    class="mt-2 space-y-2"
                  >
                    <input type="hidden" name="decision" value={decision.id} />
                    <label class="block space-y-1">
                      <span class="font-medium">What must be true in its place</span>
                      <.textarea id={"reverse-text-#{decision.id}"} name="text" value="" rows="2" />
                    </label>
                    <p>
                      Koba then does step {@step.number} and all later steps again, without their earlier
                      results. What is pushed, released, or deployed stays, and the new change goes
                      through the same steps.
                    </p>
                    <.button
                      type="submit"
                      variant="outline"
                      size="sm"
                      data-confirm={"Reverse this decision? Koba does step #{@step.number} and all later steps again. What is pushed, released, or deployed stays."}
                    >
                      Reverse
                    </.button>
                  </form>
                </details>
              </li>
            </ul>
            <.lines
              title="Criteria"
              lines={for c <- list(@handoff["criteria"]), do: "#{c["id"]}: #{c["text"]}"}
            />
            <.lines title="Evidence" lines={@handoff["evidence"] |> list() |> Enum.map(&evidence/1)} />
            <.lines title="Findings" lines={@handoff["findings"] |> list() |> Enum.map(&finding/1)} />
            <.lines title="Files" lines={list(@handoff["files"])} />
            <.lines title="Proof" lines={if @proof, do: @proof.conditions, else: []} />
            <.lines
              title="Tries"
              lines={
                if tl(@step.tries) != [],
                  do:
                    for({label, try} <- @step.tries, do: "#{label}: #{word(try)}#{model(try, ", ")}"),
                  else: []
              }
            />
            <.try_texts run={@run} tries={@step.tries} />
          </div>
        </details>
      </div>
    </li>
    """
  end

  # The text of each tab that Koba saved before a new try took the tab (#72). HEEx escapes the text.
  attr :run, :map, required: true
  attr :tries, :list, required: true

  defp try_texts(assigns) do
    texts =
      for {label, try} <- assigns.tries,
          text <- Work.TabText.list(assigns.run, try),
          do: {label, try, text}

    assigns = assign(assigns, :texts, texts)

    ~H"""
    <div :if={@texts != []} data-try-texts class="space-y-1">
      <p class="font-medium">Transcripts of the older tries</p>
      <details
        :for={{label, try, text} <- @texts}
        id={"try-text-#{try.id}-#{DateTime.to_unix(text.at)}"}
        data-try-text={try.id}
        phx-mounted={JS.ignore_attributes("open")}
      >
        <summary class="cursor-pointer">
          {label}: the text of its tab, saved {local_time(text.at)}
        </summary>
        <p :if={text.cut?} class="mt-1 text-muted-foreground">
          The text is long. This is only its end.
        </p>
        <pre class="mt-1 max-h-96 overflow-auto rounded-md border bg-muted/40 p-2 whitespace-pre-wrap wrap-anywhere">{text.text}</pre>
      </details>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :lines, :list, required: true

  defp lines(assigns) do
    ~H"""
    <div :if={@lines != []}>
      <p class="font-medium">{@title}</p>
      <ul class="list-disc pl-4">
        <li :for={line <- @lines}>{line}</li>
      </ul>
    </div>
    """
  end

  # A program or the owner has the same states as Claude, but not always the same words.
  defp state(%{state: "waits", attempt: %{kind: "owner"}}),
    do: {"waits for you", "lucide-circle-question-mark", @amber}

  defp state(%{state: state, attempt: %{kind: "fix"}}) when state in ~w(starting working),
    do: {"corrects a failure", "lucide-loader-circle motion-safe:animate-spin", @blue}

  # The program starts again after its correction.
  defp state(%{state: "done", attempt: %{kind: "fix"}}),
    do: {"corrected", "lucide-circle-check", @blue}

  defp state(%{state: "answered", answers: answers}) do
    {name, icon, color} = @states["answered"]
    api? = Enum.all?(answers, &(&1.closed_by == "api"))
    {if(api?, do: "answered from the API", else: name), icon, color}
  end

  defp state(step), do: Map.fetch!(@states, step.state)

  defp word(attempt) do
    {name, _, _} = state(%{state: attempt.state, attempt: attempt})
    if attempt.old, do: "#{name}, and then started again by you", else: name
  end

  # The model of a try of Claude. An old try has none, and then the page says nothing.
  defp model(attempt, before \\ "")
  defp model(nil, _before), do: nil

  defp model(attempt, before) do
    if name = Work.Models.name(attempt), do: before <> name
  end

  defp more?(step, handoff, proof) do
    step.decisions != [] or proof != nil or match?([_, _ | _], step.tries) or
      Enum.any?(~w(criteria evidence findings files), &(list(handoff[&1]) != []))
  end

  defp proof(%{proof: %{"conditions" => [_ | _] = conditions} = proof}) do
    %{
      commit: String.slice(proof["commit"] || "", 0, 7),
      owner?: proof["owner"] == true,
      missing: Enum.count(conditions, &(!&1["ok"])),
      conditions:
        for condition <- conditions do
          name = @conditions[condition["name"]] || condition["name"]

          if condition["ok"],
            do: "Yes: #{name}. Seen: #{seen(condition)}",
            else: "No: #{name}. #{condition["text"]}"
        end
    }
  end

  defp proof(_attempt), do: nil

  # What the program saw when a condition had no item to name (#35).
  @nothing %{
    "control" => "no control file changed",
    "closes" => "no commit message closes the ticket",
    "data" => "the change removes no data",
    "scope" => "no file changed"
  }
  # A push can have hundreds of files. The line names the first ones and counts the others.
  @shown 12

  # A true condition also shows its evidence: the commit, the checks, or what the program saw.
  defp seen(%{"name" => name} = condition) do
    case for item <- list(condition["evidence"]), text = seen(name, item), text != "", do: text do
      [] ->
        @nothing[name] || "the program found nothing against it"

      items ->
        more = length(items) - @shown
        shown = items |> Enum.take(@shown) |> Enum.join(", ")
        if more > 0, do: "#{shown}, and #{more} more", else: shown
    end
  end

  defp seen(_name, %{"criterion" => id, "evidence" => evidence}), do: "#{id}: #{evidence}"
  defp seen("review", "" <> commit), do: "the review of commit #{String.slice(commit, 0, 7)}"
  defp seen("checks", "" <> check), do: "#{check} passed"
  defp seen(_name, "" <> text), do: text
  defp seen(_name, _item), do: ""

  defp conditions(%{conditions: conditions, missing: missing, owner?: owner?}) do
    count = length(conditions)

    text =
      if missing == 0,
        do: "all #{count} conditions are true",
        else: "#{missing} of #{count} conditions are not true"

    if owner?, do: text <> ", and you said yes", else: text
  end

  defp more(0), do: "Reasons and evidence"
  defp more(1), do: "1 more decision, reasons, and evidence"
  defp more(count), do: "#{count} more decisions, reasons, and evidence"

  defp evidence(%{"criterion" => id} = evidence),
    do:
      "#{id}: #{evidence["test"] || evidence["command"] || evidence["checked"] || evidence["text"]}"

  defp evidence(%{} = evidence),
    do: evidence["test"] || evidence["command"] || evidence["checked"] || evidence["text"] || ""

  defp evidence(text), do: to_string(text)

  defp finding(finding),
    do: "#{if finding["open"], do: "Open", else: "Closed"}: #{finding["text"]}"

  defp list(values) when is_list(values), do: values
  defp list(_), do: []

  defp names(steps), do: Enum.map_join(steps, ", ", &"#{&1.number}. #{&1.name}")

  defp clock(at), do: at |> local_time() |> String.slice(-5, 5)
end
