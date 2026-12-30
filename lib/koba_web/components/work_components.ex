defmodule KobaWeb.WorkComponents do
  @moduledoc "The button, the form, and the card of an agent. `KobaWeb.WorkHook` handles their events."
  use Phoenix.Component
  use SaladUI

  import KobaWeb.CoreComponents, only: [lucide: 1, number: 1, local_time: 1]

  alias Koba.Tickets.Progress
  alias Koba.Work
  alias Koba.Work.Messages

  @select "h-9 w-full rounded-md border border-input bg-background px-3 text-sm"

  @blue "text-blue-600 dark:text-blue-400"
  @amber "text-amber-700 dark:text-amber-400"
  @stone "text-stone-700 dark:text-stone-300"

  # What the state means for the owner. See decision 8 of `docs/specs/k21-questions.md`, and
  # decision 29 of `docs/specs/k23-steps-to-the-end.md`.
  @phases %{
    works:
      {"works", "lucide-loader-circle motion-safe:animate-spin", @blue,
       "The agent works. You have nothing to do."},
    # A run that does not start for 15 minutes waits, and it does not work (#168).
    not_started:
      {"waits", "lucide-hourglass", @amber,
       "The run does not start. Koba examines it. You have nothing to do now."},
    queued:
      {"in the queue", "lucide-hourglass", @stone,
       "Koba starts the next step by itself. You have nothing to do."},
    paused:
      {"paused", "lucide-circle-pause", @stone,
       "The queue is paused. Koba goes on when you start it on the page Agents."},
    # The pause of one run. See `docs/specs/k87-pause-and-update.md`.
    run_paused:
      {"paused", "lucide-circle-pause", @stone,
       "This agent is paused. Nothing of it works. Continue it when you want."},
    pausing:
      {"pauses", "lucide-circle-pause", @stone, "Koba ends the programs of this step now."},
    set_aside:
      {"set aside", "lucide-archive", @stone,
       "This ticket is set aside. Bring it back when you want."},
    ending:
      {"ends its commands", "lucide-loader-circle motion-safe:animate-spin", @blue,
       "The agent gave its result. Koba ends its commands."},
    files:
      {"waits for a ticket", "lucide-hourglass", @stone,
       "Koba goes on by itself when the other ticket is done. You have nothing to do."},
    decision:
      {"your decision", "lucide-circle-question-mark", @amber, "Your decision is needed."},
    test: {"your test", "lucide-flask-conical", @amber, "Do the test, and write the result."},
    message:
      {"finished its turn", "lucide-message-circle", @stone,
       "The agent stopped and asked you nothing. Nothing is necessary."},
    done:
      {"done", "lucide-circle-check", "text-emerald-700 dark:text-emerald-400",
       "The agent is done. Read its report."},
    open:
      {"run ended, ticket open", "lucide-circle-dashed", @amber,
       "All steps ended. The ticket is still open."},
    closed:
      {"ended, ticket closed", "lucide-circle-check", @stone,
       "The ticket closed, so Koba ended this agent."},
    failed:
      {"error", "lucide-circle-x", "text-red-700 dark:text-red-400",
       "The agent stopped with an error. Send a message to try again."},
    stopped:
      {"stopped", "lucide-circle-stop", @stone,
       "You stopped the agent. Send a message to continue."},
    interrupted:
      {"interrupted", "lucide-unplug", @stone,
       "Koba started again, so the program ended. Send a message to continue."},
    ended:
      {"ended", "lucide-circle-minus", "text-muted-foreground",
       "The session of the agent closed. Send a message to continue."}
  }

  attr :run, :map, required: true
  attr :asking, :map, default: nil, doc: "the open question of the ticket of this run"
  attr :sentence?, :boolean, default: false

  def work_state(assigns) do
    phase = Work.phase(assigns.run, questions(assigns.asking, assigns.run))
    since = if phase == :works, do: Work.not_started_since(assigns.run)
    phase = if(phase == :works, do: Work.wait(assigns.run) || (since && :not_started)) || phase
    # The pause of the queue has the same name as the pause of one run.
    key = if phase == :paused and assigns.run.pause != nil, do: :run_paused, else: phase
    {name, icon, color, sentence} = Map.fetch!(@phases, key)

    assigns =
      assign(assigns,
        phase: phase,
        name: name,
        icon: icon,
        color: color,
        sentence: sentence,
        since: since
      )

    ~H"""
    <span
      data-work-state={@run.state}
      data-phase={@phase}
      class={["inline-flex items-center gap-1.5 text-sm font-medium", @color]}
    >
      <.lucide name={@icon} class="size-4 shrink-0" />
      <span class="whitespace-nowrap">
        {@name}{if @phase == :not_started, do: " since #{local_time(@since)}"}
      </span>
    </span>
    <span :if={@sentence?} class="text-sm">{@sentence}</span>
    """
  end

  # A ticket can have an earlier agent, and the question is not from that one.
  defp questions(%{run: %{id: id}, questions: questions}, %{id: id}), do: questions
  defp questions(_, _), do: []

  @doc "Why the pages of a server have no button that starts or stops work."
  def no_work_here(assigns) do
    ~H"""
    <.alert id="no-work-here">
      <.lucide name="lucide-server" />
      <.alert_title>{Koba.ServerMode.text()}</.alert_title>
    </.alert>
    """
  end

  @doc """
  If the ticket waits for a test of the owner: its state says so, or its run is at step 15 and waits.
  `asking` is the open question of the ticket, and `run` is its active run. Each one can be nil.
  """
  def owner_test?(ticket, asking, run) do
    Koba.Tickets.Finding.kind(ticket.finding) == :to_test or test_question(asking) != nil or
      match?(%{state: "waits", step: 15}, run)
  end

  # The question of step 15 of a run with steps. "Yes" goes on, and other words go back to step 7.
  defp test_question(%{run: %{step: 15}, questions: questions}),
    do: Enum.find(questions, &(&1.reason == "koba:owner"))

  defp test_question(_asking), do: nil

  @doc "If the test of the owner is the only open question. Then `owner_test/1` shows it, and not the callout."
  def only_test?(%{questions: [_one]} = asking), do: test_question(asking) != nil
  def only_test?(_asking), do: false

  @doc """
  What the owner must test, and the two buttons for the result (#75). "It works" goes to the next step.
  "It does not work" needs a short text, and an agent gets it. Without a run, only the text is there.
  """
  attr :ticket, :map, required: true
  attr :asking, :map, default: nil
  attr :run, :map, default: nil
  attr :work, :map, required: true

  # The words that name where the owner does the test, and a version such as 1.4 or v0.8.2.
  @device ~r/\b(phones?|iphones?|ipads?|android|ios|tablets?|desktops?|laptops?|computers?|macs?|macos|windows|linux|browsers?|chrome|firefox|safari|watch(es)?|tvs?)\b/i
  @version ~r/\bv?\d+\.\d+(\.\d+)?\b/

  def owner_test(assigns) do
    question = test_question(assigns.asking)
    run = if(question, do: assigns.asking.run) || assigns.run
    run = if match?(%{state: "waits", step: 15}, run), do: run
    finding = assigns.ticket.finding

    facts =
      cond do
        question -> for %{"text" => text} <- question.parts["facts"] || [], do: text
        true -> []
      end

    message = !question && run && run.message
    sentence = if(Koba.Tickets.Finding.kind(finding) == :to_test, do: finding.quote)
    words = Enum.join(facts ++ Enum.filter([message, sentence], &is_binary/1), "\n")

    assigns =
      assign(assigns,
        question: question,
        run: run,
        facts: facts,
        message: message,
        sentence: sentence,
        # What the texts of the ticket do not name. With no text, the other sentence says all of it.
        absent:
          if(words == "",
            do: [],
            else:
              for(
                {name, pattern} <- [{"the device", @device}, {"the version", @version}],
                not (words =~ pattern),
                do: name
              )
          ),
        source: finding.source_url,
        acts?: (question != nil or run != nil) and assigns.work.allowed?
      )

    ~H"""
    <.card
      id="owner-test"
      role="region"
      aria-labelledby="owner-test-title"
      tabindex="-1"
      class="border-2 border-amber-500 outline-none dark:border-amber-500/70"
    >
      <.card_header class="rounded-t-xl bg-amber-50 px-4 py-3 sm:px-6 dark:bg-amber-950/40">
        <.card_title
          id="owner-test-title"
          class="flex items-center gap-2 text-base text-amber-900 dark:text-amber-200"
        >
          <.lucide name="lucide-user" class="size-5 shrink-0" /> Ready for you to test
        </.card_title>
      </.card_header>
      <.card_content class="space-y-4 p-4 sm:p-6">
        <div id="owner-test-steps" class="space-y-2 text-sm">
          <p class="font-medium">What to test</p>
          <ul :if={@facts != []} class="list-disc space-y-1 pl-5">
            <li :for={fact <- @facts} class="wrap-anywhere">{fact}</li>
          </ul>
          <div :if={@message} class="max-h-96 overflow-y-auto rounded-xl border p-4">
            <.agent_text text={@message} />
          </div>
          <blockquote :if={@sentence} class="border-l-2 pl-3 wrap-anywhere">
            {@sentence}
            <a :if={@source} href={@source} class="ml-1 underline underline-offset-4">Source</a>
          </blockquote>
          <p
            :if={@facts == [] and !@message and !@sentence}
            id="owner-test-missing"
            class="text-amber-800 dark:text-amber-300"
          >
            The steps of the test are missing. The ticket does not say what to test, on which device, or
            which version. Open the issue to find them, or write them there.
          </p>
          <p :if={@absent != []} id="owner-test-absent" class="text-amber-800 dark:text-amber-300">
            These steps of the test are missing: this text does not name {Enum.join(@absent, " or ")}.
            Open the issue to find them, or write them there.
          </p>
        </div>
        <div :if={@acts?} class="space-y-3">
          <.button
            :if={@question}
            id="test-works"
            phx-click="work-answer"
            phx-value-question={@question.id}
            phx-value-answer="Yes"
            phx-value-button="test-works"
            phx-disable-with="Sending…"
          >
            <.lucide name="lucide-check" class="mr-2" /> It works
          </.button>
          <.button
            :if={!@question}
            id="test-works"
            phx-click="work-say"
            phx-value-run={@run.id}
            phx-value-step="16"
            phx-disable-with="Sending…"
          >
            <.lucide name="lucide-check" class="mr-2" /> It works
          </.button>
          <details id="test-fails" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}>
            <summary class={[
              button_variant(%{variant: "outline", size: "default"}),
              "cursor-pointer list-none"
            ]}>
              <.lucide name="lucide-x" class="mr-2" /> It does not work
            </summary>
            <form
              id="test-fails-form"
              phx-submit={if @question, do: "work-answer", else: "work-say"}
              class="mt-3 space-y-2"
            >
              <input :if={@question} type="hidden" name="question" value={@question.id} />
              <input :if={!@question} type="hidden" name="run" value={@run.id} />
              <input :if={!@question} type="hidden" name="step" value="7" />
              <label class="block space-y-1 text-sm">
                <span class="font-medium">What does not work? An agent gets this text.</span>
                <textarea
                  id="test-fails-text"
                  name={if @question, do: "answer", else: "text"}
                  rows="3"
                  required
                  maxlength="4000"
                  class="w-full rounded-md border border-input bg-background px-3 py-2 text-sm shadow-xs focus-visible:ring-2 focus-visible:ring-ring"
                ></textarea>
              </label>
              <.button type="submit" size="sm" variant="destructive" phx-disable-with="Sending…">
                Send it back to an agent
              </.button>
            </form>
          </details>
        </div>
        <p
          :if={!@acts? and @work.allowed?}
          id="owner-test-no-run"
          class="text-sm text-muted-foreground"
        >
          No run of Koba waits at this test, so Koba has no button for the result. Write the result in
          the issue.
        </p>
      </.card_content>
    </.card>
    """
  end

  @doc "Starts an agent for the ticket, or shows the one that works on it."
  attr :ticket, :map, required: true
  attr :work, :map, required: true
  attr :label, :string, default: "Start", doc: "the text of the button that starts an agent"

  def work_button(assigns) do
    assigns =
      assign(assigns,
        run: Work.of(assigns.work.active, assigns.ticket),
        asking: Work.of(assigns.work.asking, assigns.ticket),
        line: Work.of(assigns.work.queue, assigns.ticket)
      )

    ~H"""
    <.link
      :if={!@run and @line}
      navigate="/agents#queue"
      data-in-queue
      class="mb-1 flex items-center gap-1.5 text-xs whitespace-nowrap text-muted-foreground underline-offset-4 hover:underline"
    >
      <.lucide name="lucide-list-ordered" class="size-3.5 shrink-0" /> In the queue
    </.link>
    <.link
      :if={@run}
      navigate={"/tickets/#{@ticket.repository}/#{@ticket.number}"}
      class="block space-y-0.5 text-xs text-muted-foreground"
    >
      <.work_state run={@run} asking={@asking} />
      <span :if={@run.step} class="block whitespace-nowrap">Step {@run.step}</span>
    </.link>
    <.button
      :if={!@run and !@line and @work.allowed?}
      variant="outline"
      size="sm"
      phx-click="work-open"
      phx-value-repository={@ticket.repository}
      phx-value-number={@ticket.number}
      aria-label={"Start work on #{number(@ticket.number)}"}
    >
      <.lucide name="lucide-bot" class="mr-2" /> {@label}
    </.button>
    """
  end

  @doc "The form that starts an agent."
  attr :work, :map, required: true

  def work_dialog(assigns) do
    assigns = assign(assigns, select: @select, start: assigns.work.start)

    ~H"""
    <.dialog :if={@start} id="start-work" open={true} on-close="work-close">
      <.dialog_content class="max-h-[90vh] overflow-y-auto">
        <.dialog_header>
          <.dialog_title>Start work on {number(@start.ticket.number)}</.dialog_title>
          <.dialog_description>
            {@start.ticket.title}
            <span :if={@start[:again]} id="start-again-text" class="mt-2 block">
              The old agent ends, and its history stays. The new one gets a new worktree from the branch <code>{@start.again.branch}</code>.
            </span>
          </.dialog_description>
        </.dialog_header>
        <form id="start-work-form" phx-change="work-change" phx-submit="work-start" class="space-y-4">
          <fieldset class="space-y-2">
            <legend class="text-sm font-medium">Where</legend>
            <label class="flex items-start gap-2 text-sm">
              <input
                type="radio"
                name="start[place]"
                value="headless"
                checked={@start.form["place"] == "headless"}
                class="mt-1"
              />
              <span>
                Headless
                <span class="block text-xs text-muted-foreground">
                  Koba runs each step on this computer, and you see it on this page.
                </span>
              </span>
            </label>
            <label class="flex items-start gap-2 text-sm">
              <input
                type="radio"
                name="start[place]"
                value="rex"
                checked={@start.form["place"] == "rex"}
                class="mt-1"
              />
              <span>
                Rex
                <span class="block text-xs text-muted-foreground">
                  A new session with one tab for each step, also from another computer.
                </span>
              </span>
            </label>
          </fieldset>

          <label :if={@start.form["place"] == "rex"} class="block space-y-1 text-sm">
            <span class="font-medium">Rex server</span>
            <select name="start[server]" class={@select}>
              <.server_options servers={@work.servers} value={@start.form["server"]} />
            </select>
            <span :if={!@work.servers} class="text-xs text-muted-foreground">
              Koba looks for the servers…
            </span>
          </label>

          <div class="grid gap-4 sm:grid-cols-2">
            <label class="block space-y-1 text-sm">
              <span class="font-medium">Start at step</span>
              <select name="start[step]" class={@select}>
                <.step_options value={@start.form["step"]} />
              </select>
            </label>
            <label :if={@start.ticket.work == []} class="block space-y-1 text-sm">
              <span class="font-medium">Kind of change</span>
              <select name="start[kind]" class={@select}>
                {Phoenix.HTML.Form.options_for_select(Work.kinds(), @start.form["kind"])}
              </select>
            </label>
          </div>

          <label class="block space-y-1 text-sm">
            <span class="font-medium">Message for the agent (optional)</span>
            <.textarea name="start[text]" value={@start.form["text"]} rows="3" />
          </label>

          <fieldset :if={!@start[:again]} class="grid gap-4 sm:grid-cols-2">
            <legend class="sr-only">Only for the queue</legend>
            <label class="block space-y-1 text-sm">
              <span class="font-medium">In the queue for</span>
              <select name="start[due]" class={@select}>
                {Phoenix.HTML.Form.options_for_select(
                  [{"Today", "today"}, {"This week", "week"}, {"Later", "later"}],
                  @start.form["due"]
                )}
              </select>
            </label>
            <label class="block space-y-1 text-sm">
              <span class="font-medium">In the queue after ticket</span>
              <.input
                name="start[after]"
                id="start-after"
                value={@start.form["after"]}
                placeholder="None"
              />
            </label>
          </fieldset>

          <.no_checks :if={@start.unchecked?} id="start-no-checks" />

          <p :if={@start.error} role="alert" class="text-sm text-red-700 dark:text-red-400">
            {@start.error}
          </p>
          <.dialog_footer class="gap-2">
            <.button
              :if={!@start[:again]}
              type="submit"
              name="queue"
              value="true"
              variant="outline"
            >
              <.lucide name="lucide-list-ordered" class="mr-2" /> Add to the queue
            </.button>
            <.button type="submit" phx-disable-with="Starting…">
              <.lucide name="lucide-bot" class="mr-2" /> Start the agent
            </.button>
          </.dialog_footer>
        </form>
      </.dialog_content>
    </.dialog>
    """
  end

  @doc "Says early that Koba must ask, and not after an hour of work."
  attr :id, :string, required: true

  def no_checks(assigns) do
    ~H"""
    <.alert id={@id}>
      <.lucide name="lucide-triangle-exclamation-point" />
      <.alert_title>This repository has no checks</.alert_title>
      <.alert_description>
        Koba has no evidence that the change works, so it stops at step 12 and asks you before the push.
        To prevent this, add a task <code>checks</code>
        to <code>mise.toml</code>, or name a program in <code>.koba/steps/09.md</code>.
      </.alert_description>
    </.alert>
    """
  end

  attr :servers, :list, required: true
  attr :value, :string, required: true

  def server_options(assigns) do
    ~H"""
    <option value="" selected={@value in [nil, ""]}>This computer</option>
    <option
      :for={server <- named(@servers, @value)}
      value={server.label}
      selected={server.label == @value}
      disabled={!server.reachable?}
    >
      {server.label}{if !server.reachable?, do: " (no answer)"}
    </option>
    """
  end

  # The default is in the list also before Koba has the answer of `rex hosts`.
  defp named(nil, value) when value in [nil, ""], do: []
  defp named(nil, value), do: [%{label: value, reachable?: true}]
  defp named(servers, _value), do: Enum.filter(servers, & &1.label)

  @doc "The steps, for a list of the form."
  attr :value, :string, default: nil

  def step_options(assigns) do
    ~H"""
    <option
      :for={{number, name} <- Progress.steps()}
      value={number}
      selected={to_string(number) == @value}
    >
      {number}. {name}
    </option>
    """
  end

  @doc "What an agent does, and how to help it. A decision has its own callout above this."
  attr :run, :map, required: true
  attr :work, :map, required: true
  attr :asking, :map, default: nil
  attr :messages, :list, default: []

  def work_run(assigns) do
    run = assigns.run
    questions = questions(assigns.asking, run)

    assigns =
      assign(assigns,
        phase: Work.phase(run, questions),
        open?: questions != [],
        answers: Work.Questions.answers(run)
      )

    ~H"""
    <div id={"run-" <> @run.id} class="space-y-4">
      <%!-- The callout above already says that a decision is necessary. --%>
      <div
        :if={@phase != :decision}
        id="agent-state"
        role="status"
        tabindex="-1"
        class="flex flex-wrap items-center gap-x-3 gap-y-1 rounded-md outline-offset-4"
      >
        <.work_state run={@run} asking={@asking} sentence?={true} />
      </div>

      <ul :if={@answers != []} id="last-answers" class="space-y-1 text-sm">
        <li
          :for={question <- @answers}
          data-closed-by={question.closed_by}
          class="flex items-start gap-1.5 wrap-anywhere"
        >
          <.lucide
            name={if question.state == "answered", do: "lucide-check", else: "lucide-minus"}
            class="mt-0.5 shrink-0"
          />
          <span class="line-clamp-3 min-w-0">
            {question.parts["question"]} <span class="font-medium">{closed(question)}</span>,
            <span class="text-muted-foreground">{time(question.closed_at)}</span>
          </span>
          <%!-- Until step 11 has its commit, the owner can decide about a control file again. --%>
          <.button
            :if={@work.allowed? and Work.can_change_answer?(question)}
            id={"change-answer-#{question.id}"}
            size="sm"
            variant="outline"
            phx-click="work-change-answer"
            phx-value-question={question.id}
          >
            Change this answer
          </.button>
        </li>
      </ul>

      <p :if={@run.step} class="flex flex-wrap gap-x-4 gap-y-1 text-sm">
        <span data-agent-step={@run.step} class="font-medium">
          {Koba.Work.StepsList.place_text(@run)}
        </span>
        <span :if={@run.step_text} class="text-muted-foreground">{@run.step_text}</span>
      </p>

      <p class="text-sm wrap-anywhere text-muted-foreground">
        <span :if={@run.place == "headless"}>Headless on this computer</span>
        <span :if={@run.place == "rex"}>
          Rex session <code>{Work.label(@run)}</code> on {@run.server || "this computer"}
        </span>
        · <code>{@run.folder}</code>
        <span :for={environment <- List.wrap(Koba.Work.Environment.show(@run))} data-environment>
          · database <code>{environment.database}</code>
          · ports <code>{environment.ports}</code>
          · temporary folder <code>{environment.folder}</code>
        </span>
        · started {local_time(@run.started_at)}
        <span :for={text <- List.wrap(Koba.RunsReview.Usage.run_text(@run))} data-run-use>
          · {text}
        </span>
      </p>

      <.agent_message
        :if={@run.message && @run.state != "asks"}
        run={@run}
        phase={@phase}
        open?={@open?}
      />
      <.terminal :if={@run.state != "asks"} run={@run} work={@work} />

      <details
        :if={@open? and @work.allowed?}
        id={"actions-" <> @run.id}
        phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
      >
        <summary class="cursor-pointer text-sm">More actions</summary>
        <div class="mt-3 space-y-4">
          <.actions run={@run} work={@work} messages={@messages} />
        </div>
      </details>
      <.actions
        :if={!@open? and @work.allowed?}
        run={@run}
        work={@work}
        messages={@messages}
      />

      <details id={"events-" <> @run.id} phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}>
        <summary class="cursor-pointer text-sm">What the agent did</summary>
        <div class="mt-2 space-y-3">
          <.owner_words run={@run} messages={@messages} />
          <.agent_events run={@run} conversation={@run.id} />
        </div>
      </details>
    </div>
    """
  end

  @doc "All words of the owner to this agent, and if the agent got them."
  attr :run, :map, required: true
  attr :messages, :list, required: true

  def owner_words(assigns) do
    ~H"""
    <div :if={@messages != []} id={"words-" <> @run.id} class="space-y-1 text-xs">
      <p class="font-medium">Your messages</p>
      <ul class="space-y-1">
        <li :for={message <- @messages} data-words={message.state} class="flex gap-3">
          <time class="shrink-0 text-muted-foreground tabular-nums">{time(message.saved_at)}</time>
          <span class="min-w-0 wrap-anywhere">
            <span :if={message.author == "program"} class="font-medium">A program:</span>
            <span :if={message.author == "koba"} class="font-medium">Koba:</span>
            {message.text}
            <span class="text-muted-foreground">
              {case message.state do
                "answered" -> "(the agent answered it at #{time(message.answered_at)})"
                "got" -> "(the agent got it at #{time(message.got_at)})"
                "saved" -> "(Koba has it, and the agent does not have it yet)"
                _ -> "(the agent did not get it)"
              end}
              {if message.way == "interrupt", do: "It interrupted the command of the agent."}
              {if message.moved_to, do: "Koba gave it to step #{message.moved_to}."}
            </span>
          </span>
        </li>
      </ul>
    </div>
    """
  end

  @doc "Where the newest message of the owner is. After an error, its words are in the text field again."
  attr :run, :map, required: true
  attr :messages, :list, required: true

  def message_state(assigns) do
    assigns =
      assign(assigns,
        message: List.last(assigns.messages),
        lost?: Messages.words(assigns.run, assigns.messages) != ""
      )

    ~H"""
    <p
      :if={@message && @lost?}
      id="message-problem"
      role="alert"
      class="text-sm wrap-anywhere text-red-700 dark:text-red-400"
    >
      The agent did not get this message. {@message.problem}
    </p>
    <p
      :if={@message && !@lost?}
      id="message-state"
      role="status"
      class="flex items-center gap-1.5 text-sm text-muted-foreground"
    >
      <.lucide
        name={if @message.state in ~w(got answered), do: "lucide-check", else: "lucide-clock"}
        class="shrink-0"
      />
      {case @message.state do
        "answered" -> "The agent answered at #{time(@message.answered_at)}"
        "got" -> "The agent has it since #{time(@message.got_at)}"
        _ -> "Koba has it. The agent does not have it yet"
      end}
    </p>
    """
  end

  @doc "The text field for a message. A new message gets a new field, so the browser cannot keep an old text."
  attr :run, :map, required: true
  attr :messages, :list, required: true

  def message_field(assigns) do
    last = List.last(assigns.messages)
    words = Messages.words(assigns.run, assigns.messages)

    id =
      "text-#{assigns.run.id}" <>
        if(last, do: "-#{last.id}#{if words != "", do: "-again"}", else: "")

    assigns = assign(assigns, id: id, words: words)

    ~H"""
    <label class="block space-y-1 text-sm">
      <span class="font-medium">Your message</span>
      <.textarea id={@id} name="text" value={@words} rows="3" />
    </label>
    """
  end

  @doc "The worktree of the last agent is gone, or its computer does not say it."
  attr :run, :map, required: true
  attr :work, :map, required: true

  def worktree_state(assigns) do
    ~H"""
    <.alert :if={@run.worktree == "gone"} id="worktree-gone">
      <.lucide name="lucide-folder-x" />
      <.alert_title>The worktree of this agent is gone</.alert_title>
      <.alert_description class="space-y-3">
        <p class="wrap-anywhere">
          The folder <code>{@run.folder}</code>
          is not on {@run.server || "this computer"} any more, so this agent cannot go on.
        </p>
        <.button
          :if={@work.allowed?}
          id="start-again"
          size="sm"
          phx-click="work-again"
          phx-value-id={@run.id}
        >
          <.lucide name="lucide-bot" class="mr-2" /> Start again
        </.button>
      </.alert_description>
    </.alert>
    <p
      :if={@run.worktree == "unknown" and @run.server != nil}
      id="worktree-unknown"
      class="text-sm text-muted-foreground"
    >
      The computer {@run.server} did not say if the worktree of this agent is there. Koba looks again before it
      sends something.
    </p>
    """
  end

  @doc "The last events of an agent, and how to continue its conversation in a terminal."
  attr :run, :map, required: true
  attr :conversation, :string, default: nil
  attr :last, :integer, default: 12

  def agent_events(assigns) do
    events = assigns.run.events |> Enum.reverse() |> Enum.take(assigns.last)
    assigns = assign(assigns, :events, events)

    ~H"""
    <ol class="space-y-1 text-xs">
      <li :for={event <- @events} class="flex gap-3">
        <time class="shrink-0 text-muted-foreground tabular-nums">{clock(event["at"])}</time>
        <span class="shrink-0 font-medium">{event_name(event)}</span>
        <span class="line-clamp-2 min-w-0 wrap-anywhere text-muted-foreground">{event["text"]}</span>
      </li>
    </ol>
    <p :if={@conversation} class="mt-3 text-xs wrap-anywhere text-muted-foreground">
      To continue in a terminal, stop the agent, and then run in its worktree:
      <code>claude --resume {@conversation}</code>
    </p>
    """
  end

  defp closed(%{state: "answered", answer: answer}), do: answer
  defp closed(%{closed_by: "message", answer: text}), do: "You wrote: #{text}"
  defp closed(%{closed_by: "terminal", answer: text}), do: "In the terminal: #{text}"
  defp closed(%{closed_by: "stop"}), do: "Closed, because you stopped the agent"
  defp closed(_question), do: "Closed without an answer"

  defp time(nil), do: "a time that Koba does not know"
  defp time(at), do: at |> local_time() |> String.slice(-5, 5)

  @doc "The last words of the agent: an error, a test, a report, or a message."
  attr :run, :map, required: true
  attr :phase, :atom, required: true
  attr :open?, :boolean, required: true

  def agent_message(%{run: %{state: "failed"}} = assigns) do
    ~H"""
    <.alert id="agent-error" variant="destructive">
      <.lucide name="lucide-circle-x" />
      <.alert_title>Error of the agent</.alert_title>
      <.alert_description data-agent-message class="max-h-96 overflow-y-auto">
        <.agent_text text={@run.message} />
      </.alert_description>
    </.alert>
    """
  end

  def agent_message(%{open?: true} = assigns) do
    ~H"""
    <details id="agent-message" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}>
      <summary class="cursor-pointer text-sm">Message of the agent</summary>
      <div data-agent-message class="mt-2 max-h-96 overflow-y-auto rounded-xl border p-4">
        <.agent_text text={@run.message} />
      </div>
    </details>
    """
  end

  def agent_message(assigns) do
    ~H"""
    <section aria-labelledby="agent-message-title" class="space-y-2">
      <h4 id="agent-message-title" class="text-sm font-semibold">
        {case @phase do
          :test -> "Test for you"
          phase when phase in [:done, :open] -> "Report of the agent"
          _ -> "Message of the agent"
        end}
      </h4>
      <div data-agent-message class="max-h-96 overflow-y-auto rounded-xl border p-4">
        <.agent_text text={@run.message} />
      </div>
    </section>
    """
  end

  @doc "The terminal of an agent on Rex, with the keys that a question needs."
  attr :run, :map, required: true
  attr :work, :map, required: true
  attr :terminal?, :boolean, default: true, doc: "if there is a terminal to show"
  attr :app?, :boolean, default: nil, doc: "the button for the Rex app, also after the end"

  def terminal(assigns) do
    run = assigns.run
    active? = run.place == "rex" and run.session != nil and run.finished_at == nil
    terminal? = active? and assigns.terminal?

    assigns =
      assign(assigns,
        screen: terminal? && assigns.work.screens[run.id],
        terminal?: terminal?,
        app?: if(assigns.app? == nil, do: active?, else: assigns.app?)
      )

    ~H"""
    <pre
      :if={@screen}
      data-screen
      class="max-h-96 overflow-auto rounded-xl border bg-muted p-4 text-xs"
    ><code>{@screen}</code></pre>

    <div
      :if={(@terminal? or @app?) and @work.allowed?}
      class="flex flex-wrap items-center gap-2"
    >
      <.button
        :if={@terminal?}
        variant="outline"
        size="sm"
        phx-click="work-screen"
        phx-value-id={@run.id}
      >
        <.lucide name="lucide-terminal" class="mr-2" />
        {if @screen, do: "Read the terminal again", else: "Show the terminal"}
      </.button>
      <.button :if={@screen} variant="ghost" size="sm" phx-click="work-hide" phx-value-id={@run.id}>
        Hide
      </.button>
      <.button
        :if={@app?}
        id="open-in-rex"
        variant="outline"
        size="sm"
        phx-click="work-show"
        phx-value-id={@run.id}
      >
        <.lucide name="lucide-app-window" class="mr-2" /> Open in the Rex app
      </.button>
      <%!-- The session of a step takes no keys. --%>
      <span
        :if={@screen && @run.mode == "single"}
        class="flex flex-wrap items-center gap-1 text-xs"
      >
        Send a key:
        <.button
          :for={key <- ~w(1 2 3 4 up down enter escape)}
          variant="outline"
          size="sm"
          phx-click="work-key"
          phx-value-id={@run.id}
          phx-value-key={key}
          phx-value-prompt={get_in(@work, [:prompts, @run.id, :id])}
        >
          {key}
        </.button>
      </span>
    </div>
    """
  end

  attr :run, :map, required: true
  attr :work, :map, required: true
  attr :messages, :list, required: true

  defp actions(assigns) do
    run = assigns.run

    assigns =
      assign(assigns,
        select: @select,
        new?: not Work.talked?(run),
        next: min((run.step || 0) + 1, 20),
        writes?:
          run.state not in ["starting", "asks"] and run.worktree != "gone" and
            not (run.state == "working" and run.place == "headless")
      )

    ~H"""
    <form :if={@writes?} id={"say-" <> @run.id} phx-submit="work-say" class="space-y-3">
      <input type="hidden" name="run" value={@run.id} />
      <.message_field run={@run} messages={@messages} />
      <div class="flex flex-wrap items-end gap-3">
        <label class="block w-72 max-w-full space-y-1 text-sm">
          <span class="font-medium">Go to step</span>
          <select name="step" class={@select}>
            <option value="">Stay at this step</option>
            <.step_options />
          </select>
        </label>
        <.button type="submit" size="sm" phx-disable-with="Sending…">Send</.button>
        <.button
          type="button"
          variant="outline"
          size="sm"
          phx-click="work-say"
          phx-value-run={@run.id}
          phx-value-step={!@new? && @next}
        >
          {if @new?, do: "Start again", else: "Next: #{@next}. #{step_name(@next)}"}
        </.button>
      </div>
    </form>
    <.message_state run={@run} messages={@messages} />

    <div class="flex flex-wrap items-center gap-2">
      <.button
        :if={!@run.finished_at}
        variant="outline"
        size="sm"
        phx-click="work-stop"
        phx-value-id={@run.id}
      >
        <.lucide name="lucide-circle-stop" class="mr-2" /> Stop the agent
      </.button>
      <.button
        :if={@run.place == "headless"}
        variant="ghost"
        size="sm"
        class="h-auto min-h-9 whitespace-normal"
        phx-click="work-push"
        phx-value-id={@run.id}
        phx-value-allow={to_string(!@run.may_push)}
      >
        {if @run.may_push,
          do: "May push: yes. Take it back",
          else: "May push: no. Permit it from the next message"}
      </.button>
    </div>
    """
  end

  @doc "The text of an agent, with its Markdown."
  attr :text, :string, required: true

  def agent_text(assigns) do
    ~H"""
    <div class="agent-text text-sm">{KobaWeb.Markdown.html(@text)}</div>
    """
  end

  def step_name(number),
    do: Progress.steps() |> List.keyfind(number, 0, {number, "Step of the repository"}) |> elem(1)

  defp clock(seconds) when is_integer(seconds),
    do: seconds |> DateTime.from_unix!() |> local_time() |> String.slice(-5, 5)

  defp clock(_), do: ""

  defp event_name(%{"event" => "step", "step" => step}), do: "Step #{step}"
  defp event_name(%{"event" => "UserPromptSubmit"}), do: "Message"
  defp event_name(%{"event" => "Stop"}), do: "Answer"
  defp event_name(%{"event" => "ask"}), do: "Question"
  defp event_name(%{"event" => "PermissionRequest", "tool" => tool}), do: "Asks for #{tool}"
  defp event_name(%{"event" => "note"}), do: "Note"
  defp event_name(%{"event" => "failed"}), do: "Error"
  defp event_name(%{"event" => "say"}), do: "Claude"
  defp event_name(%{"event" => "retry"}), do: "No answer"
  defp event_name(%{"event" => "slow"}), do: "Slow command"
  defp event_name(%{"event" => "result", "error" => _}), do: "Error"
  defp event_name(%{"event" => "result"}), do: "Result"
  defp event_name(%{"event" => "refused", "tool" => "StructuredOutput"}), do: "Wrong result"
  defp event_name(%{"tool" => "Bash"}), do: "Command"
  defp event_name(%{"tool" => tool}), do: tool
  defp event_name(%{"event" => event}), do: event
end
