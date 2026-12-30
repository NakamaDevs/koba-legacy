defmodule KobaWeb.RunLocation do
  @moduledoc "Where a run works in Rex, and which actions its workspace permits. It has no control. See K76."
  use Phoenix.Component

  import KobaWeb.CoreComponents, only: [read_time: 1]
  alias Phoenix.LiveView.JS

  attr :location, :map, required: true
  attr :check, :map, default: nil, doc: "the result of `Koba.Inspection.Live.check/1`, or nil"
  attr :checking?, :boolean, default: false
  attr :live?, :boolean, default: true, doc: "false on a server, which asks Rex nothing"

  def run_location(assigns) do
    ~H"""
    <details
      id="run-location"
      data-state={@location.state}
      class="min-w-0 rounded-lg border px-4 text-sm"
      phx-mounted={JS.ignore_attributes("open")}
    >
      <summary class="flex min-h-11 cursor-pointer flex-wrap items-center justify-between gap-x-2 font-medium">
        <span>Rex location</span>
        <span id="run-location-state" class="text-muted-foreground">{state(@location.state)}</span>
      </summary>
      <div class="space-y-4 pb-4">
        <p :if={@location.note} id="run-location-note">{@location.note}</p>
        <dl class="grid gap-x-4 gap-y-2 sm:grid-cols-2">
          <div :for={{id, title, value} <- facts(@location)} class="min-w-0">
            <dt class="text-muted-foreground">{title}</dt>
            <dd id={"run-location-#{id}"} class="[overflow-wrap:anywhere]">{value || "Unknown"}</dd>
          </div>
        </dl>
        <div :if={@live?} id="run-location-live" class="space-y-2">
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h3 class="font-medium">Live check</h3>
            <button
              type="button"
              id="run-location-check"
              phx-click="check-location"
              disabled={@checking?}
              class="inline-flex min-h-11 items-center gap-1.5 rounded-md border px-3 font-medium transition-colors hover:bg-muted focus-visible:outline-ring disabled:opacity-60"
            >
              <span
                class={["lucide-refresh-cw size-4", @checking? && "animate-spin"]}
                aria-hidden="true"
              ></span>
              {if @checking?, do: "Checking", else: "Check now"}
            </button>
          </div>
          <p class="text-muted-foreground">
            Koba asks Rex for the session, the tab and the pane, and reads the last lines. It sends nothing to the pane.
          </p>
          <div :if={@check} id="run-location-check-result" data-state={@check.state} class="space-y-2">
            <p role="status" class="flex flex-wrap gap-x-2">
              <span class={["font-medium", check_tone(@check.state)]}>{check_state(@check.state)}</span>
              <span class="text-muted-foreground">Checked {read_time(@check.at)}</span>
            </p>
            <p id="run-location-check-note">{@check.note}</p>
            <p class="text-muted-foreground">
              Session {@check.session} · Tab {@check.tab} · Pane {@check.pane}
              <span :if={@check.attempt}> · {@check.attempt}</span>
            </p>
            <pre
              :if={@check.text not in [nil, ""]}
              id="run-location-pane"
              aria-label="The last lines of the pane, as plain text"
              tabindex="0"
              class="max-h-96 overflow-auto rounded-md border bg-muted/40 p-3 font-mono text-xs leading-snug whitespace-pre"
            >{@check.text}</pre>
            <p
              :if={@check.state == :confirmed and @check.text in [nil, ""]}
              class="text-muted-foreground"
            >
              The pane shows no text, or Rex gave no text in time.
            </p>
          </div>
        </div>
        <div>
          <h3 id="run-location-actions-title" class="font-medium">Actions</h3>
          <ul
            id="run-location-actions"
            aria-labelledby="run-location-actions-title"
            class="mt-1 divide-y"
          >
            <li
              :for={action <- @location.actions}
              data-action={action.name}
              data-state={action.state}
              class="py-2"
            >
              <p class="flex flex-wrap justify-between gap-x-2">
                <span>{String.capitalize(action.name)}</span>
                <span class="text-muted-foreground">{allowed(action.state)}</span>
              </p>
              <p :if={action.reason} class="text-muted-foreground [overflow-wrap:anywhere]">
                {action.reason}
              </p>
            </li>
          </ul>
        </div>
      </div>
    </details>
    """
  end

  defp facts(location) do
    [
      {"computer", "Computer", location.computer},
      {"server", "Rex server", location.server},
      {"session", "Session", location.session},
      {"block", "Block", location.block},
      {"attempt", "Step attempt", location.attempt},
      {"seen", "Last observation", location.seen_at && read_time(location.seen_at)}
    ]
  end

  defp state(:confirmed), do: "Confirmed"
  defp state(:stale), do: "Stale"
  defp state(:unknown), do: "Unknown"

  defp check_state(:confirmed), do: "Confirmed now"
  defp check_state(:missing), do: "Not there now"
  defp check_state(:unknown), do: "Not known"

  defp check_tone(:confirmed), do: "text-emerald-700 dark:text-emerald-400"
  defp check_tone(:missing), do: "text-rose-700 dark:text-rose-300"
  defp check_tone(:unknown), do: "text-amber-700 dark:text-amber-400"

  defp allowed(:available), do: "Allowed by policy"
  defp allowed(:unavailable), do: "Not available"
  defp allowed(:unknown), do: "Unknown"
end
