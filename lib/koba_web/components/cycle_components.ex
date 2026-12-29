defmodule KobaWeb.CycleComponents do
  @moduledoc "The filter \"Current cycle\", the order, and the line of a project. See `docs/specs/k47-current-cycle-first.md`."
  use Phoenix.Component
  use SaladUI

  import KobaWeb.CoreComponents,
    only: [lucide: 1, plural: 2, plural: 3, read_time: 1, slug: 1, words: 1]

  alias Koba.Cycle

  @priorities %{1 => "Urgent", 2 => "High", 3 => "Medium", 4 => "Low"}

  @doc "The choice of the address. A value that Koba does not know is the default."
  def choice(params) do
    default = if Koba.Workspace.config()["first_view"] == "all", do: :all, else: :current

    %{
      default: default,
      show: Map.get(%{"all" => :all, "current" => :current}, params["cycle"], default),
      order: if(params["order"] == "date", do: :date, else: :priority)
    }
  end

  @doc "The address of a page with a choice. Only a value that is not the default is in it."
  def choice_path(page, choice, repositories \\ [], more \\ []) do
    query =
      [
        repos: repositories != [] && Enum.join(repositories, ","),
        cycle: choice.show != choice.default && Atom.to_string(choice.show),
        order: choice.order == :date && "date"
      ]
      |> Enum.filter(&elem(&1, 1))
      |> Kernel.++(more)

    if query == [], do: page, else: page <> "?" <> URI.encode_query(query)
  end

  attr :page, :string, required: true
  attr :choice, :map, required: true
  attr :repositories, :list, default: []
  attr :more, :list, default: []
  attr :tickets, :list, required: true, doc: "all tickets of the page, from `Koba.Cycle.mark/1`"

  def cycle_filter(assigns) do
    assigns =
      assign(assigns,
        hidden: Cycle.hidden(assigns.tickets, assigns.choice.show),
        sources: Cycle.sources(assigns.tickets)
      )

    ~H"""
    <section class="space-y-2" aria-label="Current cycle">
      <div class="flex flex-wrap gap-x-6 gap-y-2">
        <nav id="cycle-filter" aria-label="Which tickets" class="flex flex-wrap gap-2">
          <.chip
            :for={{show, text} <- [current: "Current cycle", all: "All open"]}
            on={@choice.show == show}
            to={choice_path(@page, %{@choice | show: show}, @repositories, @more)}
          >
            {text}
          </.chip>
        </nav>
        <nav id="cycle-order" aria-label="Order" class="flex flex-wrap gap-2">
          <.chip
            :for={{order, text} <- [priority: "Priority first", date: "Date first"]}
            on={@choice.order == order}
            to={choice_path(@page, %{@choice | order: order}, @repositories, @more)}
          >
            {text}
          </.chip>
        </nav>
      </div>
      <p :if={@hidden > 0} id="cycle-hidden" class="text-sm text-muted-foreground" role="status">
        {plural(@hidden, "ticket")} outside the current cycle {if @hidden == 1, do: "is", else: "are"} not here.
      </p>
      <details :if={@sources != []} id="cycle-sources" class="text-sm">
        <summary class="cursor-pointer py-1">Where the cycle comes from</summary>
        <ul class="mt-1 space-y-1 text-muted-foreground">
          <li :for={item <- @sources} class="break-words">
            <span class="font-medium text-foreground">{source_text(item.source)}</span>
            {Enum.join(item.repositories, ", ")}
          </li>
        </ul>
      </details>
    </section>
    """
  end

  attr :failures, :list, required: true, doc: "from `Koba.Observer.failures/0`"

  @doc "Says that a tracker did not answer, so that old tickets do not look like new ones."
  def no_answer(assigns) do
    ~H"""
    <.alert :if={@failures != []} id="no-answer" role="status">
      <.lucide
        name="lucide-triangle-exclamation-point"
        class="text-amber-700 dark:text-amber-400"
      />
      <.alert_title>The last read of the tickets failed for some repositories</.alert_title>
      <.alert_description>
        <p>
          GitHub or Linear did not give an answer that Koba can use. The page has the last good tickets.
        </p>
        <details>
          <summary class="cursor-pointer py-1">
            {plural(length(@failures), "repository", "repositories")}
          </summary>
          <ul>
            <li :for={failure <- @failures} class="break-words">
              {failure.repository}: {read_time(failure.failed_at)}
              <span :if={failure.reason} class="block text-muted-foreground">{failure.reason}</span>
            </li>
          </ul>
        </details>
      </.alert_description>
    </.alert>
    """
  end

  attr :organizations, :list, required: true, doc: "from `Koba.Trusted.without_list/2`"

  @doc "Says which GitHub organizations have no list of trusted accounts, so agents read each comment."
  def no_trusted_list(assigns) do
    ~H"""
    <.alert :if={@organizations != []} id="no-trusted-list" role="status">
      <.lucide
        name="lucide-triangle-exclamation-point"
        class="text-amber-700 dark:text-amber-400"
      />
      <.alert_title>Some organizations have no list of trusted accounts</.alert_title>
      <.alert_description>
        <p>
          Koba gives the comments of each account to an agent for {Enum.join(@organizations, ", ")}.
          Add <code>trusted</code> to <code>koba.json</code>, with the accounts of each organization.
        </p>
      </.alert_description>
    </.alert>
    """
  end

  attr :omitted, :map, default: nil, doc: "the field `omitted` of a ticket"

  @doc "The number and the accounts of the comments that Koba left out of a ticket. Never their text."
  def omitted_comments(assigns) do
    assigns = assign(assigns, text: Koba.Trusted.omitted_text(assigns.omitted))

    ~H"""
    <p :if={@text} id="omitted-comments" class="text-sm text-muted-foreground">
      {@text} An agent does not get their text.
    </p>
    """
  end

  attr :missing?, :boolean, required: true

  def no_linear_key(assigns) do
    assigns = assign(assigns, server?: Koba.ServerMode.on?())

    ~H"""
    <.alert :if={@missing?} id="no-linear-key">
      <.lucide name="lucide-key-round" />
      <.alert_title>Koba has no key for Linear</.alert_title>
      <.alert_description>
        Tickets in Linear are not here. Set <code>LINEAR_API_KEY</code>
        <span :if={@server?}>in the <code>.env</code> file of the server, then deploy again.</span>
        <span :if={!@server?}>in <code>mise.local.toml</code>, then start Koba again.</span>
      </.alert_description>
    </.alert>
    """
  end

  attr :on, :boolean, required: true
  attr :to, :string, required: true
  slot :inner_block, required: true

  defp chip(assigns) do
    ~H"""
    <.link
      patch={@to}
      aria-current={@on && "true"}
      class={button_variant(%{variant: if(@on, do: "default", else: "outline"), size: "sm"})}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  @not_known ["no_access", "not_read"]

  @doc "The name of a source, or why there is none."
  def source_text(%{"source" => nil, "why" => why}) when why in @not_known,
    do: "The cycle is not known, so these tickets are all here: #{why(why)}."

  def source_text(%{"source" => nil, "why" => why}),
    do: "No cycle, so all tickets are here: #{why(why)}."

  def source_text(%{"source" => "status", "why" => "iteration_gap"}),
    do: "The column Status of the board, because no iteration is for today."

  def source_text(%{"source" => "status"}),
    do: "The column Status of the board, because it has no Iteration field."

  def source_text(source), do: "#{source["name"]} (#{source["start"]} to #{source["end"]})"

  defp why("no_current_cycle"), do: "the team has no current cycle"
  defp why("no_cycles"), do: "the team does not use cycles"
  defp why("no_board"), do: "the repository has no project board"
  defp why("no_access"), do: "the GitHub token cannot read the project board"
  defp why("not_read"), do: "Koba did not read it yet"

  # The text in the line of a project, where the space is small.
  defp short(%{"source" => nil, "why" => why}) when why in @not_known,
    do: "Cycle not known: #{why(why)}"

  defp short(%{"source" => nil, "why" => why}), do: "No cycle: #{why(why)}"
  defp short(%{"source" => "status"}), do: "Cycle: the column Status"
  defp short(source), do: source_text(source)

  attr :ticket, :map, required: true
  attr :priority?, :boolean, default: true

  @doc "The priority and the date of a ticket, and if it is in the current cycle."
  def plan_line(assigns) do
    ticket = assigns.ticket
    late? = ticket.due != nil and Date.before?(ticket.due, today())
    assigns = assign(assigns, priority: @priorities[ticket.priority], late?: late?)

    ~H"""
    <p
      :if={(@priority? && @priority) || @ticket.due || @ticket.in_cycle != nil}
      class="flex flex-wrap items-center gap-x-3 gap-y-0.5 text-xs text-muted-foreground"
    >
      <span :if={@priority? && @priority} class="font-medium text-foreground">{@priority}</span>
      <span
        :if={@ticket.due}
        data-due
        class={["whitespace-nowrap", @late? && "font-medium text-red-700 dark:text-red-400"]}
      >
        {if @late?, do: "Late, due", else: "Due"} {@ticket.due}
      </span>
      <span
        :if={@ticket.in_cycle != nil}
        data-cycle={if @ticket.in_cycle, do: "in", else: "out"}
        class="inline-flex items-center gap-1"
      >
        <.lucide :if={@ticket.in_cycle} name="lucide-refresh-cw" class="size-3" />
        {if @ticket.in_cycle, do: "Current cycle", else: "Not in the cycle: #{outside(@ticket)}"}
      </span>
    </p>
    """
  end

  defp outside(ticket) do
    case Cycle.reason(ticket) do
      :answer -> "waits for your answer"
      :agent -> "it has an agent"
      :local -> "local work"
      :started -> "started"
      :not_started -> if own = ticket.cycle["own"], do: "planned for #{own}", else: "not started"
    end
  end

  # The day of this computer, as for the iterations of a board.
  defp today, do: NaiveDateTime.local_now() |> NaiveDateTime.to_date()

  attr :projects, :list, required: true
  attr :choice, :map, required: true

  @doc "One line for each project, from `Koba.Cycle.projects/3`."
  def project_lines(assigns) do
    ~H"""
    <ul class="divide-y">
      <li
        :for={project <- @projects}
        id={"home-" <> slug(project.name)}
        class="space-y-1 py-3 first:pt-0 last:pb-0"
      >
        <div class="flex flex-wrap items-baseline justify-between gap-x-4">
          <.link
            navigate={choice_path("/tickets", @choice, [project.name])}
            class="min-w-0 font-medium break-words underline-offset-4 hover:underline"
          >
            {project.name}
          </.link>
          <span
            :if={project.waiting > 0}
            class="text-sm font-medium text-amber-700 dark:text-amber-400"
          >
            {project.waiting} for you
          </span>
        </div>
        <p :for={source <- project.sources} class="text-xs text-muted-foreground">{short(source)}</p>
        <p class="flex flex-wrap items-center gap-x-3 gap-y-1 text-sm">
          <span class="text-muted-foreground">
            {if project.shown < project.open, do: "#{project.shown} of "}{plural(
              project.open,
              "open ticket"
            )}
          </span>
          <span :for={{state, count} <- project.states} data-state={state} class="whitespace-nowrap">
            <span class="font-medium tabular-nums">{count}</span> {words(state)}
          </span>
        </p>
        <p
          :if={project.started > 0 or project.in_work > 0 or project.waiting_outside > 0}
          class="flex flex-wrap gap-x-3 text-xs text-muted-foreground"
        >
          <span :if={project.started > 0}>{project.started} started</span>
          <span :if={project.in_work > 0}>{project.in_work} in work here</span>
          <span :if={project.waiting_outside > 0}>
            {project.waiting_outside} more for you outside the cycle
          </span>
        </p>
      </li>
    </ul>
    """
  end
end
