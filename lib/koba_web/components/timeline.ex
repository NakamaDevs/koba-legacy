defmodule KobaWeb.Timeline do
  @moduledoc "The recorded results of a ticket. Both the work list and the full ticket use this component."
  use KobaWeb, :html
  alias Koba.Delivery.Review
  alias Koba.Work.History

  def load(socket, params, base) do
    scope = {Map.take(params, ~w(evidence run attempt)), base}
    socket |> assign(:evidence_scope, scope) |> refresh()
  end

  def refresh(%{assigns: %{evidence_scope: {params, base}}} = socket) do
    attempts = History.read(socket.assigns.runs)
    outcome = Koba.Delivery.Outcome.for_ticket(socket.assigns.ticket, attempts)
    data = History.window(attempts, params)
    {rows, page} = Map.pop!(data, :rows)
    selected = page.selected && page.selected.id

    ticket = socket.assigns.ticket
    media = media_root(socket.assigns.work, ticket)
    clip = media && History.recording(attempts)

    shown = MapSet.new(rows, & &1.run_id)

    review = %{
      correction: Review.correction(attempts),
      overlaps: Review.overlaps(attempts),
      # Only the runs of the attempts that the page shows now.
      places: Review.places(Enum.filter(socket.assigns.runs, &(&1.id in shown)))
    }

    state =
      page
      |> Map.put(:review, review)
      |> Map.put(:media, media)
      |> Map.put(:clip, clip)
      |> Map.put(:outcome, outcome)
      |> Map.put(:base, base)
      |> Map.put(:selected, selected)

    socket
    |> assign(:timeline, state)
    # A window has the newest first. The page shows the attempts in the order of their time.
    |> Phoenix.LiveView.stream(:results, Enum.reverse(rows),
      reset: true,
      dom_id: &"timeline-#{&1.id}"
    )
  end

  def refresh(socket), do: socket

  defp media_root(work, ticket) do
    if work[:media?] && Koba.Workspace.clone(ticket.repository),
      do: "/tickets/#{ticket.repository}/#{ticket.number}/evidence"
  end

  def feature(work, [result | _]) do
    with root when is_binary(root) <- media_root(work, result),
         clip when is_map(clip) <- History.recording(result.repository, result.run) do
      %{root: root, clip: clip, ticket: "#{result.repository} ##{result.number}"}
    else
      _ -> nil
    end
  end

  def feature(_, _), do: nil

  attr :root, :string, required: true
  attr :clip, :map, required: true
  attr :ticket, :string, default: nil, doc: "The ticket, when the page shows more than one"

  def recording(assigns) do
    ~H"""
    <details id="watch-demo" class="group/demo min-w-0" phx-mounted={JS.ignore_attributes("open")}>
      <summary class="inline-flex min-h-11 cursor-pointer items-center gap-2 rounded-lg border bg-background px-4 text-sm font-medium shadow-xs hover:bg-muted">
        <.lucide name="lucide-video" class="size-4" />
        Demo<span :if={@ticket} class="font-normal text-muted-foreground">{@ticket}</span>
      </summary>
      <div class="my-3 space-y-2 text-sm">
        <.media
          id={"featured-#{@clip.id}-#{@clip.index}"}
          kind="demo"
          src={"#{@root}/#{@clip.run_id}/#{@clip.id}/#{@clip.index}"}
          label={@clip.label}
        />
        <p class="text-xs text-muted-foreground [overflow-wrap:anywhere]">
          {@clip.label} · Step {@clip.step}
        </p>
      </div>
    </details>
    """
  end

  attr :id, :string, required: true
  attr :kind, :string, required: true
  attr :src, :string, required: true
  attr :label, :string, required: true

  # The browser owns this element, so an update of the page does not stop a recording.
  defp media(assigns) do
    ~H"""
    <div id={@id} phx-hook=".Media" phx-update="ignore">
      <video
        :if={@kind == "demo"}
        src={@src}
        class="max-h-[55dvh] w-full rounded-lg bg-black"
        controls
        playsinline
        preload="none"
        aria-label={@label}
      />
      <img
        :if={@kind == "screenshot"}
        src={@src}
        class="max-h-[55dvh] w-full rounded-lg border object-contain"
        loading="lazy"
        alt={@label}
      />
      <div role="alert" class="py-2 text-sm" hidden>
        {if @kind == "demo", do: "Recording", else: "Screenshot"} unavailable.
        <button type="button" class="min-h-11 px-2 underline underline-offset-4">Try again</button>
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Media">
      export default {
        mounted() {
          const file = this.el.querySelector("video, img")
          const alert = this.el.querySelector("[role=alert]")
          const show = failed => {
            alert.hidden = !failed
            file.hidden = failed
          }
          const video = file.tagName === "VIDEO"
          file.addEventListener("error", () => show(true))
          file.addEventListener(video ? "loadedmetadata" : "load", () => show(false))
          alert.querySelector("button").addEventListener("click", () => {
            show(false)
            if (video) {
              file.load()
              file.play().catch(() => {})
              file.focus()
            } else {
              file.src = file.getAttribute("src")
            }
          })
          // The file can fail before the hook starts.
          if (video ? file.error : file.complete && file.naturalWidth === 0) show(true)
        }
      }
    </script>
    """
  end

  defp result_path(page, filter, row) do
    query = if filter == "all", do: [], else: [evidence: filter]
    query = if row, do: query ++ [run: row.run_id, attempt: row.id], else: query
    join = if String.contains?(page.base, "?"), do: "&", else: "?"
    path = if query == [], do: page.base, else: page.base <> join <> URI.encode_query(query)
    path <> if(row, do: "#timeline-#{row.id}", else: "#evidence")
  end

  defp tone(state) when state in ~w(failed returned changes_needed missing),
    do: "text-rose-700 dark:text-rose-300"

  defp tone(state) when state in ~w(done passed), do: "text-emerald-700 dark:text-emerald-300"

  defp tone(state) when state in ~w(waits working starting),
    do: "text-amber-700 dark:text-amber-300"

  defp tone(_), do: "text-muted-foreground"

  defp item_icon(kind) when kind in ["checked revision", "reviewed revision", "commit"],
    do: "lucide-git-commit-horizontal"

  defp item_icon("screenshot"), do: "lucide-image"
  defp item_icon("demo"), do: "lucide-video"
  defp item_icon("diagram"), do: "lucide-workflow"
  defp item_icon("monitoring"), do: "lucide-activity"
  defp item_icon("pull request"), do: "lucide-git-pull-request"
  defp item_icon("command"), do: "lucide-terminal"
  defp item_icon("check"), do: "lucide-list-checks"
  defp item_icon("decision"), do: "lucide-milestone"
  defp item_icon("test"), do: "lucide-flask-conical"
  defp item_icon("link"), do: "lucide-link"
  defp item_icon(_), do: "lucide-file-text"

  defp source("program"), do: "Program"
  defp source("owner"), do: "Owner"
  defp source("fix"), do: "Correction"
  defp source(_), do: "Agent"

  attr :page, :map, required: true
  attr :pair, :map, required: true

  # A failure and the attempt that corrected it, side by side. Each side opens its attempt.
  defp correction(assigns) do
    ~H"""
    <section id="failure-and-correction" aria-label="Failure and correction" class="min-w-0 text-sm">
      <p class="mb-1 text-xs font-medium text-muted-foreground">
        Step {@pair.after.step}. {@pair.after.name} failed and then passed{if @pair.fixes > 0,
          do: " after #{plural(@pair.fixes, "correction")}",
          else: ""}
      </p>
      <div class="grid min-w-0 gap-2 sm:grid-cols-2">
        <.link
          :for={{title, side} <- [{"Before", @pair.before}, {"After", @pair.after}]}
          id={"correction-#{String.downcase(title)}"}
          patch={result_path(@page, "all", side)}
          class="block min-w-0 rounded-lg border p-3 [overflow-wrap:anywhere] hover:bg-muted/60 focus-visible:outline-ring"
        >
          <span class="flex flex-wrap items-baseline gap-x-2 text-xs">
            <span class="font-semibold">{title}</span>
            <span class={["font-medium", tone(side.state)]}>{words(side.state)}</span>
            <span class="text-muted-foreground">Try {side.attempt} · {read_time(side.at)}</span>
          </span>
          <span class="mt-1 line-clamp-3 block">{side.text || "No text recorded."}</span>
          <span class="mt-1 block text-xs text-muted-foreground">
            Revision {side.revision || "not recorded"}
          </span>
        </.link>
      </div>
    </section>
    """
  end

  attr :page, :map, required: true
  attr :rows, :any, required: true
  attr :finding, :map, required: true

  def evidence(assigns) do
    ~H"""
    <.card id="evidence" class="min-w-0 gap-3 scroll-mt-20">
      <.card_header class="gap-2">
        <div class="flex flex-wrap items-center justify-between gap-2">
          <.card_title class="text-lg" aria-level="2">Evidence</.card_title>
          <span :if={@page.total > 0} class="text-xs text-muted-foreground">
            {plural(@page.total, "attempt")} · Oldest first
          </span>
        </div>
        <.recording :if={@page.clip} root={@page.media} clip={@page.clip} />
        <KobaWeb.DeliveryComponents.outcome result={@page.outcome} />
        <.correction :if={@page.review.correction} page={@page} pair={@page.review.correction} />
        <nav :if={@page.total > 0} aria-label="Evidence filter" class="flex flex-wrap gap-1">
          <.link
            :for={
              {filter, label, count} <- [
                {"all", "All", @page.total},
                {"failures", "Failures", @page.failures},
                {"artifacts", "Artifacts", @page.artifacts}
              ]
            }
            id={"evidence-#{filter}"}
            patch={result_path(@page, filter, nil)}
            aria-current={filter == @page.filter && "true"}
            class={[
              button_variant(%{
                variant: if(filter == @page.filter, do: "secondary", else: "ghost"),
                size: "sm"
              }),
              "min-h-11 gap-1.5! px-2 text-xs"
            ]}
          >
            {label} <span class="text-muted-foreground tabular-nums">{count}</span>
          </.link>
        </nav>
      </.card_header>
      <.card_content class="min-w-0 space-y-3 text-sm [overflow-wrap:anywhere]">
        <p :if={@page.unavailable} id="evidence-unavailable" role="status">
          This attempt is unavailable for this ticket and filter.
        </p>
        <p
          :if={@page.total == 0 && !@page.outcome.workflow && @page.outcome.targets == []}
          id="no-results"
          class="text-muted-foreground"
        >
          No checks recorded yet.
        </p>
        <div id="evidence-timeline-box" class="space-y-3">
          <.link
            :if={@page.next}
            patch={result_path(@page, @page.filter, @page.next)}
            id="timeline-older"
            class={button_variant(%{variant: "outline", size: "sm"})}
          >Earlier attempts</.link>
          <ol id="evidence-timeline" phx-update="stream" class="min-w-0">
            <li
              :if={@page.total > 0}
              id="empty-filter"
              class="hidden only:block text-muted-foreground"
            >
              No result matches this filter.
            </li>
            <li
              :for={{id, row} <- @rows}
              id={id}
              data-state={row.state}
              aria-current={row.id == @page.selected && "step"}
              class="relative ml-2 min-w-0 scroll-mt-20 border-l pl-4 last:border-transparent"
            >
              <span class={[
                "absolute top-3 -left-1.5 size-3 rounded-full border-2 border-card bg-current",
                tone(row.state)
              ]} />
              <.link
                id={"open-#{row.id}"}
                patch={result_path(@page, @page.filter, row)}
                class="group block rounded-md py-2 pr-1 hover:bg-muted/60 focus-visible:outline-ring"
              >
                <span class="flex flex-wrap items-baseline gap-x-2 gap-y-1">
                  <span class="font-medium underline-offset-4 group-hover:underline">{row.step}. {row.name}</span>
                  <span class={["text-xs font-medium", tone(row.state)]}>{words(row.state)}</span>
                  <.badge :if={row.old} variant="outline">Replaced</.badge>
                </span>
                <span class="mt-0.5 block text-xs leading-5 text-muted-foreground">
                  Run {row.run} · Try {row.attempt} · {source(row.kind)}
                  <span :if={row.turn}>· Turn {row.turn}</span>
                  · {read_time(row.finished_at || row.started_at)}
                </span>
                <span
                  :if={row.summary && row.id != @page.outcome.last[:id]}
                  class="mt-1 block leading-5"
                >{row.summary}</span>
                <span
                  :if={row.items != [] and row.id != @page.selected}
                  class="mt-1 block text-xs text-muted-foreground"
                >
                  {row.items |> Enum.map(& &1.kind) |> Enum.uniq() |> Enum.take(5) |> Enum.join(" · ")}
                </span>
              </.link>
              <div
                :if={row.id == @page.selected}
                id={"result-#{row.id}"}
                class="mb-3 rounded-lg border bg-muted/30 p-3"
              >
                <p
                  :if={place = @page.review.places[row.id]}
                  id={"place-#{row.id}"}
                  data-rex-place
                  class="mb-2 flex flex-wrap items-center gap-x-2 text-xs text-muted-foreground"
                >
                  <.lucide name="lucide-terminal" class="size-3.5" />
                  <span>Rex: {place.computer}</span>
                  <span>· Session {place.session}</span>
                  <span>· Tab {place.tab}</span>
                  <span>· Pane {place.pane}</span>
                  <span :if={place.seen_at}>· Seen {read_time(place.seen_at)}</span>
                </p>
                <p :if={row.items == []} class="text-xs text-muted-foreground">No attached result.</p>
                <ul :if={row.items != []} id="result-items" class="divide-y">
                  <li
                    :for={item <- row.items}
                    data-result={item.kind}
                    data-status={item.status}
                    class="flex min-w-0 items-start gap-2 py-2 first:pt-0"
                  >
                    <.lucide
                      name={item_icon(item.kind)}
                      class="mt-0.5 size-4 shrink-0 text-muted-foreground"
                    />
                    <div class="min-w-0 flex-1">
                      <p class="text-xs text-muted-foreground first-letter:uppercase">
                        {item.kind} · <span class={tone(item.status)}>{item.status}</span>
                      </p>
                      <a
                        :if={item.href}
                        href={item.href}
                        target="_blank"
                        rel="noopener noreferrer"
                        class="inline-block py-1 underline underline-offset-4"
                      >
                        {item.label} <.lucide name="lucide-external-link" class="inline size-3" />
                      </a>
                      <span :if={!item.href}>{item.label}</span>
                      <p
                        :if={where = Review.visibility(item)}
                        data-visibility={where}
                        class="flex items-start gap-1 text-xs text-muted-foreground"
                      >
                        <.lucide
                          name={if where == :private, do: "lucide-lock", else: "lucide-globe"}
                          class="mt-0.5 size-3 shrink-0"
                        />
                        {Review.visibility_text(where)}
                      </p>
                      <details
                        :if={@page.media && is_integer(item[:media])}
                        id={"media-#{row.id}-#{item.media}"}
                        class="group mt-1"
                        phx-mounted={JS.ignore_attributes("open")}
                      >
                        <summary class="cursor-pointer py-2 font-medium">
                          {if item.kind == "demo", do: "Watch demo", else: "View screenshot"}
                        </summary>
                        <.media
                          id={"#{if item.kind == "demo", do: "clip", else: "still"}-#{row.id}-#{item.media}"}
                          kind={item.kind}
                          src={"#{@page.media}/#{row.run_id}/#{row.id}/#{item.media}"}
                          label={item.label}
                        />
                      </details>
                    </div>
                  </li>
                </ul>
                <nav aria-label="Adjacent attempts" class="mt-2 flex flex-wrap justify-between gap-1">
                  <.link
                    :if={@page.older}
                    id="evidence-older"
                    patch={result_path(@page, @page.filter, @page.older)}
                    class={button_variant(%{variant: "outline", size: "sm"})}
                  >Earlier</.link>
                  <.link
                    :if={@page.newer}
                    id="evidence-newer"
                    patch={result_path(@page, @page.filter, @page.newer)}
                    class={button_variant(%{variant: "outline", size: "sm"})}
                  >Later</.link>
                </nav>
              </div>
            </li>
          </ol>
          <.link
            :if={@page.previous}
            patch={result_path(@page, @page.filter, @page.previous)}
            id="timeline-newer"
            class={button_variant(%{variant: "outline", size: "sm"})}
          >Later attempts</.link>
        </div>
        <details
          :if={@page.review.overlaps != []}
          id="overlapping-attempts"
          class="border-t pt-2"
          phx-mounted={JS.ignore_attributes("open")}
        >
          <summary class="cursor-pointer py-2 font-medium">
            Overlapping attempts
            <span class="text-xs font-normal text-muted-foreground tabular-nums">
              {length(@page.review.overlaps)}
            </span>
          </summary>
          <p class="text-xs text-muted-foreground">
            These attempts worked at the same time. The timeline above shows them one after the other.
          </p>
          <ul class="divide-y text-xs">
            <li
              :for={pair <- Enum.take(@page.review.overlaps, 20)}
              data-overlap={if pair.same_run, do: "run", else: "runs"}
              class="space-y-0.5 py-2"
            >
              <p :for={side <- [pair.first, pair.second]}>
                <.link
                  patch={result_path(@page, "all", side)}
                  class="underline underline-offset-4"
                >
                  Run {side.run} · {side.step}. {side.name} · Try {side.attempt}
                </.link>
                <span class={tone(side.state)}>{words(side.state)}</span>
                <span class="text-muted-foreground">· Started {read_time(side.started_at)}</span>
              </p>
              <p class="text-muted-foreground">
                Together from {read_time(pair.from)} until {read_time(pair.until)}{if pair.same_run,
                  do: ", in the same run",
                  else: ", in two runs"}
              </p>
            </li>
          </ul>
          <p :if={length(@page.review.overlaps) > 20} class="text-xs text-muted-foreground">
            The list shows the 20 newest of {length(@page.review.overlaps)} pairs.
          </p>
        </details>
        <details
          id="tracker-observation"
          class="border-t pt-2"
          open={@page.total == 0 && !@page.outcome.workflow && @page.outcome.targets == []}
        >
          <summary class="cursor-pointer py-2 font-medium">Current status</summary>
          <p class="text-xs text-muted-foreground">
            <code :if={@finding.state != :unknown}>{@finding.rule}</code>
            <span :if={@finding.since}> · Since {Calendar.strftime(@finding.since, "%Y-%m-%d")}</span>
          </p>
          <p :if={@finding.missing_releases != []}>
            Missing releases {Enum.join(@finding.missing_releases, ", ")}
          </p>
          <p :if={@finding.quote} class="my-2">{@finding.quote}</p>
          <p :if={!@finding.quote}>No activity confirmed.</p>
          <a
            :if={@finding.source_url}
            href={@finding.source_url}
            class={button_variant(%{variant: "link", size: "sm"}) <> " px-0!"}
          >Source</a>
        </details>
      </.card_content>
    </.card>
    """
  end
end
