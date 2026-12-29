defmodule KobaWeb.ReleaseComponents do
  @moduledoc """
  The release tasks of the queue, the timeline of the releases, and the weeks of the quality, for the page Releases.
  See `docs/specs/k86-release-in-the-queue.md`.
  """
  use KobaWeb, :html

  alias Koba.Delivery.Quality
  alias Koba.{ReleaseHistory, Releases}
  alias Koba.Releases.{Program, Task}

  @automatic "Koba releases finished work by itself. It asks nobody, the release is public, and the version on " <>
               "this computer changes."

  attr :tasks, :list, required: true
  attr :repositories, :list, required: true
  attr :settings, :map, required: true
  attr :allowed?, :boolean, required: true

  def release_tasks(assigns) do
    assigns = assign(assigns, automatic_text: @automatic)

    ~H"""
    <.card id="release-tasks">
      <.card_header>
        <.card_title class="text-lg">Release tasks</.card_title>
        <.card_description>
          A program does a release, without a ticket and without an agent. It makes the version, checks,
          builds, pushes, makes the release on GitHub, and updates the version on this computer. The
          <.link navigate={~p"/agents"} class="underline underline-offset-4">queue</.link>
          starts it at its turn.
        </.card_description>
      </.card_header>
      <.card_content class="space-y-5">
        <form
          :if={@allowed? && @repositories != []}
          id="release-add"
          phx-submit="release-add"
          class="flex flex-wrap items-end gap-3"
        >
          <label class="space-y-1 text-sm">
            <span class="block font-medium">Repository</span>
            <select
              id="release-add-repository"
              name="repository"
              class="h-9 rounded-md border border-input bg-background px-2 text-sm"
            >
              <option :for={name <- @repositories} value={name}>{name}</option>
            </select>
          </label>
          <label class="space-y-1 text-sm">
            <span class="block font-medium">Due</span>
            <select
              id="release-add-due"
              name="due"
              class="h-9 rounded-md border border-input bg-background px-2 text-sm"
            >
              <option value="today">Today</option>
              <option value="week">This week</option>
              <option value="later">Later</option>
            </select>
          </label>
          <.button
            type="submit"
            size="sm"
            data-confirm="Koba then releases the finished work of this repository. The release is public."
          >
            <.lucide name="lucide-tag" class="mr-2" /> Add a release
          </.button>
        </form>

        <p :if={@tasks == []} id="release-tasks-empty" class="text-sm text-muted-foreground">
          No release task yet.
        </p>

        <ul :if={@tasks != []} class="divide-y rounded-lg border">
          <li :for={task <- @tasks} id={"release-task-#{task.id}"} class="space-y-2 p-3 text-sm">
            <div class="flex flex-wrap items-start justify-between gap-3">
              <div class="min-w-0">
                <p class="font-medium wrap-anywhere">
                  {task.repository}
                  <span :if={task.version}>· {task.version}</span>
                  <.badge variant="secondary" class="ml-1">{state_text(task.state)}</.badge>
                  <.badge :if={task.automatic} variant="outline" class="ml-1">Automatic</.badge>
                </p>
                <p class={[
                  "wrap-anywhere",
                  if(task.state == "failed",
                    do: "text-red-700 dark:text-red-400",
                    else: "text-muted-foreground"
                  )
                ]}>
                  {task_text(task)}
                </p>
              </div>
              <div :if={@allowed?} class="flex gap-2">
                <.button
                  :if={task.state == "failed"}
                  id={"release-again-#{task.id}"}
                  variant="outline"
                  size="sm"
                  phx-click="release-again"
                  phx-value-line={task.line_id}
                >
                  Try again
                </.button>
                <.button
                  :if={task.state in ~w(waits failed)}
                  id={"release-remove-#{task.id}"}
                  variant="ghost"
                  size="sm"
                  phx-click="release-remove"
                  phx-value-line={task.line_id}
                  aria-label={"Remove the release of #{task.repository}"}
                >
                  Remove
                </.button>
              </div>
            </div>
            <ol :if={task.state != "waits"} class="grid gap-1 sm:grid-cols-2 lg:grid-cols-3">
              <li
                :for={part <- Task.parts()}
                data-part={part}
                data-state={Task.state(task, part)}
                class="rounded-md border p-2"
              >
                <p class="flex items-center justify-between gap-2">
                  <span class="font-medium">{Task.title(part)}</span>
                  <span class="text-xs text-muted-foreground">
                    {part_state(Task.state(task, part))}
                  </span>
                </p>
                <p :if={part_time(task, part)} class="text-xs text-muted-foreground">
                  {part_time(task, part)}
                </p>
                <p :if={task.parts[part]["text"]} class="text-xs wrap-anywhere">
                  {task.parts[part]["text"]}
                </p>
                <details :if={log = Program.log(task, part)} class="mt-1">
                  <summary class="cursor-pointer text-xs text-muted-foreground">Log</summary>
                  <pre class="mt-1 max-h-72 overflow-auto rounded border p-2 text-xs" phx-no-format>{log}</pre>
                </details>
              </li>
            </ol>
          </li>
        </ul>

        <div id="release-automatic" class="space-y-2 border-t pt-4">
          <h3 class="text-sm font-medium">Automatic releases</h3>
          <p class="max-w-2xl text-sm text-muted-foreground">
            Each repository starts with "Never". With "When there is unreleased work": {@automatic_text} This is for a project that has no users yet.
          </p>
          <form
            :for={name <- @repositories}
            id={"release-automatic-" <> String.replace(name, "/", "--")}
            phx-change="release-automatic"
            class="flex flex-wrap items-center gap-3 text-sm"
          >
            <input type="hidden" name="repository" value={name} />
            <span class="basis-56 font-medium wrap-anywhere">{name}</span>
            <select
              name="automatic"
              disabled={!@allowed?}
              aria-label={"Automatic releases of #{name}"}
              class="h-8 rounded-md border border-input bg-background px-1 text-sm"
            >
              {Phoenix.HTML.Form.options_for_select(
                [{"Never", "false"}, {"When there is unreleased work", "true"}],
                to_string(automatic?(@settings, name))
              )}
            </select>
            <span :if={problem(@settings, name)} class="text-amber-800 dark:text-amber-300">
              {problem(@settings, name)}
            </span>
          </form>
        </div>
      </.card_content>
    </.card>
    """
  end

  defp automatic?(settings, name),
    do: match?(%{automatic: true}, settings[String.downcase(name)])

  defp problem(settings, name) do
    case settings[String.downcase(name)] do
      %{automatic: true, problem: "" <> text} -> text
      _ -> nil
    end
  end

  defp task_text(%{state: "waits"}), do: "Waits in the queue"
  defp task_text(task), do: Releases.text(task)

  defp state_text("waits"), do: "Waits"
  defp state_text("works"), do: "Works"
  defp state_text("failed"), do: "Failed"
  defp state_text("done"), do: "Done"
  defp state_text("nothing"), do: "Nothing to release"
  defp state_text("removed"), do: "Removed"
  defp state_text("replaced"), do: "Replaced"
  defp state_text(other), do: other

  defp part_state("not_needed"), do: "Not needed"
  defp part_state(state), do: String.capitalize(state)

  defp part_time(task, part) do
    data = task.parts[part] || %{}

    with {:ok, from, _} <- DateTime.from_iso8601(data["started_at"] || ""),
         {:ok, to, _} <- DateTime.from_iso8601(data["finished_at"] || "") do
      "#{read_time(from)} · #{Quality.duration(DateTime.diff(to, from))}"
    else
      _ -> if data["started_at"], do: "Since #{String.replace(data["started_at"], "T", " ")}"
    end
  end

  ## The timeline

  attr :days, :list, required: true
  attr :group, :string, required: true

  def timeline(assigns) do
    ~H"""
    <div id="release-timeline" class="space-y-6">
      <p :if={@days == []} id="release-timeline-empty" class="text-sm text-muted-foreground">
        Koba knows no release for these filters. It reads GitHub Releases, and for a repository without
        one, the tags that match its <code>production_tag</code>.
      </p>
      <section :for={{day, releases} <- @days} id={"day-#{day}"} class="space-y-3">
        <h2 class="text-base font-semibold">{Calendar.strftime(day, "%A, %Y-%m-%d")}</h2>
        <div
          :for={{name, entries} <- ReleaseHistory.groups(releases, @group)}
          data-group={name || "none"}
          class="space-y-1"
        >
          <h3 class="text-sm font-medium">{name || "No area"}</h3>
          <.titles entries={entries} />
        </div>
        <.release :for={release <- releases} release={release} />
      </section>
    </div>
    """
  end

  attr :entries, :list, required: true

  # First the words that a person reads, and then the numbers and the links.
  defp titles(assigns) do
    ~H"""
    <ul class="space-y-0.5 text-sm">
      <li :for={{release, change} <- @entries} class="flex flex-wrap items-baseline gap-x-2">
        <.kind kind={change["kind"]} />
        <span class="wrap-anywhere">{change["title"]}</span>
        <.link
          :if={change["number"]}
          navigate={"/tickets/#{release.repository}/#{change["number"]}"}
          class="text-xs text-muted-foreground underline-offset-4 hover:underline"
        >
          {ticket_number(change["number"])}
        </.link>
        <span class="text-xs text-muted-foreground">{release.repository} {release.tag}</span>
      </li>
      <li :if={@entries == []} class="text-muted-foreground">No change that Koba could read.</li>
    </ul>
    """
  end

  attr :kind, :string, required: true

  defp kind(assigns) do
    ~H"""
    <span
      data-kind={@kind}
      class={[
        "rounded px-1.5 text-xs font-medium",
        @kind == "new" && "bg-emerald-100 text-emerald-900 dark:bg-emerald-950 dark:text-emerald-200",
        @kind == "fixed" && "bg-amber-100 text-amber-900 dark:bg-amber-950 dark:text-amber-200",
        @kind not in ~w(new fixed) && "bg-muted text-muted-foreground"
      ]}
    >
      {kind_text(@kind)}
    </span>
    """
  end

  defp kind_text("new"), do: "New"
  defp kind_text("fixed"), do: "Fixed"
  defp kind_text(_other), do: "Other work"

  defp ticket_number(number), do: if(number =~ ~r/\A\d+\z/, do: "#" <> number, else: number)

  attr :release, :map, required: true

  def release(assigns) do
    ~H"""
    <details
      id={"release-#{@release.id}"}
      data-release={@release.tag}
      class="rounded-lg border text-sm"
    >
      <summary class="flex cursor-pointer flex-wrap items-center gap-x-3 gap-y-1 p-3">
        <span class="font-medium wrap-anywhere">
          {@release.repository} {if @release.source == "waits", do: "", else: @release.name}
        </span>
        <span class="text-muted-foreground">
          {plural(length(@release.tickets), "ticket")}, {plural(
            length(@release.pulls),
            "pull request"
          )}, {plural(length(@release.other), "change")} without a ticket
        </span>
        <.badge :if={@release.incomplete != []} variant="outline">Incomplete read</.badge>
        <span :if={@release.published_at} class="text-xs text-muted-foreground">
          {Koba.Tasks.clock(@release.published_at)}
        </span>
      </summary>
      <div class="space-y-3 border-t p-3">
        <p :if={@release.url || @release.commit} class="text-xs text-muted-foreground">
          <a :if={@release.url} href={@release.url} class="underline underline-offset-4">
            {if @release.source == "tag", do: "The tag on GitHub", else: "The release on GitHub"}
          </a>
          <span :if={@release.commit}>· commit {String.slice(@release.commit, 0, 10)}</span>
          <span :if={@release.previous}>· after {@release.previous}</span>
        </p>
        <p
          :for={text <- @release.incomplete}
          data-incomplete
          class="text-amber-800 dark:text-amber-300"
        >
          {text}
        </p>
        <div :if={@release.tickets != []}>
          <h4 class="font-medium">Tickets</h4>
          <ul class="space-y-0.5">
            <li
              :for={ticket <- @release.tickets}
              data-ticket={ticket["number"]}
              class="flex flex-wrap items-baseline gap-x-2"
            >
              <.kind kind={ticket["kind"]} />
              <span class="wrap-anywhere">{ticket["title"]}</span>
              <.link
                navigate={"/tickets/#{@release.repository}/#{ticket["number"]}"}
                class="text-xs underline-offset-4 hover:underline"
              >
                {ticket_number(ticket["number"])}
              </.link>
              <span class="text-xs text-muted-foreground">{ticket["area"] || "No area"}</span>
            </li>
          </ul>
        </div>
        <div :if={@release.pulls != []}>
          <h4 class="font-medium">Pull requests</h4>
          <ul class="space-y-0.5">
            <li :for={pull <- @release.pulls} class="wrap-anywhere">
              <a href={pull["url"]} class="underline underline-offset-4">#{pull["number"]}</a>
              {pull["title"]}
              <span :if={pull["tickets"] == []} class="text-xs text-muted-foreground">
                No ticket
              </span>
            </li>
          </ul>
        </div>
        <div :if={@release.other != []} data-no-ticket>
          <h4 class="font-medium">Changes without a ticket</h4>
          <ul class="space-y-0.5">
            <li :for={change <- @release.other} class="flex flex-wrap items-baseline gap-x-2">
              <.kind kind={change["kind"]} />
              <span class="wrap-anywhere">{change["title"]}</span>
              <span class="font-mono text-xs text-muted-foreground">
                {String.slice(change["commit"] || "", 0, 10)}
              </span>
              <span class="text-xs text-muted-foreground">{change["area"] || "No area"}</span>
            </li>
          </ul>
        </div>
      </div>
    </details>
    """
  end

  attr :repository, :string, required: true
  attr :number, :any, required: true

  @doc "The first release that has a ticket, or that no release has it yet. For the page of a ticket."
  def first_release(assigns) do
    assigns = assign(assigns, first: ReleaseHistory.first(assigns.repository, assigns.number))

    ~H"""
    <p :if={@first != :unknown} id="first-release" class="text-sm text-muted-foreground">
      <%= case @first do %>
        <% {:released, release} -> %>
          First release:
          <a :if={release.url} href={release.url} class="underline underline-offset-4">
            {release.name || release.tag}
          </a>
          <span :if={!release.url}>{release.name || release.tag}</span>
          · {Koba.Tasks.clock(release.published_at)} ·
          <.link
            navigate={~p"/releases?#{[repository: @repository]}"}
            class="underline underline-offset-4"
          >
            All releases
          </.link>
        <% :waits -> %>
          No release has this ticket yet. Its work is on the default branch and waits for a release.
        <% _none -> %>
          No release has this ticket yet.
      <% end %>
    </p>
    """
  end

  ## The quality

  attr :weeks, :list, required: true
  attr :proposal, :any, required: true
  attr :faults, :list, required: true
  attr :repositories, :list, required: true
  attr :allowed?, :boolean, required: true

  def quality(assigns) do
    ~H"""
    <.card id="release-quality">
      <.card_header>
        <.card_title class="text-lg">Waiting time and faults</.card_title>
        <.card_description>
          For each week: how long tickets waited for a person, the faults that came after a release, and
          the reverts of released changes. A week without data says "no data".
        </.card_description>
      </.card_header>
      <.card_content class="space-y-4">
        <p
          :if={@proposal}
          id="quality-proposal"
          class="rounded-lg border border-amber-300 p-3 text-sm text-amber-900 dark:text-amber-200"
        >
          {@proposal}
        </p>
        <div class="overflow-x-auto">
          <table id="quality-weeks" class="w-full text-left text-sm">
            <thead class="text-xs text-muted-foreground">
              <tr>
                <th class="py-1 pr-3 font-medium">Week of</th>
                <th class="py-1 pr-3 font-medium">Waited for a person</th>
                <th class="py-1 pr-3 font-medium">Faults after a release</th>
                <th class="py-1 pr-3 font-medium">Reverts</th>
                <th class="py-1 font-medium">Releases</th>
              </tr>
            </thead>
            <tbody class="divide-y">
              <tr :for={week <- @weeks} data-week={week.week}>
                <td class="py-1 pr-3">{week.week}</td>
                <td class="py-1 pr-3">
                  {Quality.duration(week.waited)}
                  <span :if={week.waited} class="text-xs text-muted-foreground">
                    in {plural(week.tickets, "ticket")}
                  </span>
                </td>
                <td class="py-1 pr-3">{count(week.faults)}</td>
                <td class="py-1 pr-3">{count(week.reverts)}</td>
                <td class="py-1">{week.releases}</td>
              </tr>
            </tbody>
          </table>
        </div>

        <form
          :if={@allowed? && @repositories != []}
          id="fault-add"
          phx-submit="fault-add"
          class="grid gap-3 border-t pt-4 text-sm sm:grid-cols-2"
        >
          <h3 class="font-medium sm:col-span-2">Add a fault that came after a release</h3>
          <label class="space-y-1">
            <span class="block font-medium">Repository</span>
            <select
              name="repository"
              class="h-9 w-full rounded-md border border-input bg-background px-2 text-sm"
            >
              <option :for={name <- @repositories} value={name}>{name}</option>
            </select>
          </label>
          <label class="space-y-1">
            <span class="block font-medium">Version, if you know it</span>
            <.input name="version" id="fault-version" value="" placeholder="1.2.0" />
          </label>
          <label class="space-y-1 sm:col-span-2">
            <span class="block font-medium">What the fault is</span>
            <.input name="text" id="fault-text" value="" required />
          </label>
          <label class="space-y-1">
            <span class="block font-medium">The ticket that caused it, if you know it</span>
            <.input name="cause" id="fault-cause" value="" placeholder="12" />
          </label>
          <div class="flex items-end">
            <.button type="submit" size="sm">Add the fault</.button>
          </div>
        </form>

        <ul :if={@faults != []} id="faults" class="divide-y rounded-lg border text-sm">
          <li
            :for={fault <- @faults}
            id={"fault-#{fault.id}"}
            class="flex flex-wrap items-start justify-between gap-3 p-3"
          >
            <div class="min-w-0">
              <p class="wrap-anywhere">{fault.text}</p>
              <p class="text-xs text-muted-foreground">
                {fault.repository}
                <span :if={fault.version}>· {fault.version}</span>
                · {fault_source(fault.source)} · {read_time(fault.found_at)} · Caused by:
                <span data-cause>{if fault.cause,
                  do: ticket_number(fault.cause),
                  else: "not known"}</span>
              </p>
            </div>
            <.button
              :if={@allowed? && fault.source == "form"}
              variant="ghost"
              size="sm"
              phx-click="fault-remove"
              phx-value-id={fault.id}
              aria-label="Remove this fault"
            >
              Remove
            </.button>
          </li>
        </ul>
      </.card_content>
    </.card>
    """
  end

  defp count(nil), do: "no data"
  defp count(number), do: number

  defp fault_source("commit"), do: "A revert"
  defp fault_source("ticket"), do: "A ticket with a label"
  defp fault_source(_form), do: "Added by a person"
end
