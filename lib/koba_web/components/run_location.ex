defmodule KobaWeb.RunLocation do
  @moduledoc "Where a run works in Rex, and which actions its workspace permits. It has no control. See K76."
  use Phoenix.Component

  import KobaWeb.CoreComponents, only: [read_time: 1]
  alias Phoenix.LiveView.JS

  attr :location, :map, required: true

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

  defp allowed(:available), do: "Allowed by policy"
  defp allowed(:unavailable), do: "Not available"
  defp allowed(:unknown), do: "Unknown"
end
