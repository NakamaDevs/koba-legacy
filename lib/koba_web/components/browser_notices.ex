defmodule KobaWeb.BrowserNotices do
  @moduledoc """
  The notifications of the browser on the page Notifications: the button that allows this browser, and
  the setting that selects AppleScript or the browser (#87). The hook is in `assets/js/notifications.js`.
  """
  use Phoenix.Component

  attr :by, :string, required: true, doc: "applescript or browser"
  attr :act?, :boolean, required: true
  attr :server?, :boolean, default: false

  def browser_notices(assigns) do
    ~H"""
    <section
      id="browser-notices"
      aria-labelledby="browser-notices-title"
      class="space-y-4 rounded-xl border bg-card p-4 text-sm shadow-xs"
    >
      <div class="space-y-1">
        <h2 id="browser-notices-title" class="text-lg font-semibold">
          Notifications outside the page
        </h2>
        <p class="text-muted-foreground">
          One of the two shows them, so that nothing comes two times. A browser shows only the kind and
          the number of the ticket, while a page of Koba is open in it. A click opens the ticket.
        </p>
      </div>

      <div
        id="notify-by"
        data-by={@by}
        role="group"
        aria-label="What shows a notification"
        class="flex flex-wrap gap-2"
      >
        <button
          :for={
            {way, label} <- [
              {"applescript", "macOS on the computer of Koba"},
              {"browser", "Each browser that you allow"}
            ]
          }
          type="button"
          id={"notify-by-#{way}"}
          phx-click="notify-by"
          phx-value-way={way}
          aria-pressed={to_string(@by == way)}
          disabled={!@act?}
          class={[
            "inline-flex min-h-11 items-center gap-2 rounded-md border px-3 font-medium transition-colors hover:bg-muted focus-visible:outline-ring disabled:opacity-60",
            @by == way && "border-foreground bg-muted"
          ]}
        >
          <span
            class={[if(@by == way, do: "lucide-circle-check", else: "lucide-circle"), "size-4"]}
            aria-hidden="true"
          ></span>
          {label}
        </button>
      </div>
      <p
        :if={@by == "applescript" and @server?}
        id="notify-by-server"
        class="text-amber-800 dark:text-amber-300"
      >
        A server has no AppleScript, so it shows nothing with this setting.
      </p>

      <div
        id="browser-notices-this"
        phx-hook="BrowserNotices"
        phx-update="ignore"
        data-by={@by}
        class="space-y-2 border-t pt-4"
      >
        <h3 class="font-medium">This browser</h3>
        <p data-notify-state role="status" class="text-muted-foreground">
          Koba reads the state of this browser.
        </p>
        <div class="flex flex-wrap gap-2">
          <button
            type="button"
            data-notify-allow
            hidden
            class="inline-flex min-h-11 items-center gap-2 rounded-md bg-primary px-3 font-medium text-primary-foreground transition-colors hover:bg-primary/90 focus-visible:outline-ring"
          >
            <span class="lucide-bell size-4" aria-hidden="true"></span>
            Allow notifications in this browser
          </button>
          <button
            type="button"
            data-notify-try
            hidden
            class="inline-flex min-h-11 items-center gap-2 rounded-md border px-3 font-medium transition-colors hover:bg-muted focus-visible:outline-ring"
          >
            Show one now
          </button>
          <button
            type="button"
            data-notify-remove
            hidden
            class="inline-flex min-h-11 items-center gap-2 rounded-md border px-3 font-medium transition-colors hover:bg-muted focus-visible:outline-ring"
          >
            <span class="lucide-bell-off size-4" aria-hidden="true"></span> Remove this browser
          </button>
        </div>
      </div>
    </section>
    """
  end
end
