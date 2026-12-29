defmodule KobaWeb.NoticeComponents do
  @moduledoc "The button, the panel, and the rows of the kept notifications (K49)."
  use Phoenix.Component
  use SaladUI

  use Phoenix.VerifiedRoutes,
    endpoint: KobaWeb.Endpoint,
    router: KobaWeb.Router,
    statics: KobaWeb.static_paths()

  import KobaWeb.CoreComponents

  @icons %{
    "question" => {"lucide-circle-question-mark", "text-amber-700 dark:text-amber-400"},
    "failed" => {"lucide-circle-x", "text-red-700 dark:text-red-400"},
    "person" => {"lucide-hourglass", "text-amber-700 dark:text-amber-400"},
    "open" => {"lucide-circle-dashed", "text-amber-700 dark:text-amber-400"},
    "done" => {"lucide-circle-check", "text-emerald-700 dark:text-emerald-400"},
    "review" => {"lucide-circle-check", "text-emerald-700 dark:text-emerald-400"},
    "warning" => {"lucide-triangle-exclamation-point", "text-amber-700 dark:text-amber-400"},
    "computer" => {"lucide-unplug", "text-muted-foreground"}
  }

  attr :count, :integer, required: true

  def notices_button(assigns) do
    ~H"""
    <.button
      id="notices-button"
      variant="ghost"
      size="icon"
      phx-click="notices-open"
      class="relative"
      aria-haspopup="dialog"
      aria-label={if @count == 0, do: "Notifications", else: "Notifications: #{@count} open"}
    >
      <.lucide name="lucide-bell" />
      <span
        :if={@count > 0}
        id="notices-count"
        aria-hidden="true"
        class="absolute -top-0.5 -right-0.5 flex h-4 min-w-4 items-center justify-center rounded-full bg-red-600 px-1 text-[0.625rem] leading-none font-semibold text-white tabular-nums"
      >{if @count > 99, do: "99+", else: @count}</span>
    </.button>
    """
  end

  attr :notices, :map, required: true
  attr :act?, :boolean, required: true

  def notices_panel(assigns) do
    ~H"""
    <.sheet :if={@notices.items} id="notices-panel" open={true} on-close="notices-close">
      <.sheet_content side="right" class="w-full sm:w-96">
        <.sheet_header class="pr-8 text-left">
          <.sheet_title class="text-lg font-semibold">Notifications</.sheet_title>
          <.sheet_description>
            {if @notices.items == [],
              do: "Nothing waits for you.",
              else: "#{@notices.count} open. The newest are first."}
          </.sheet_description>
        </.sheet_header>
        <ul class="-mx-2 mt-4 min-h-0 flex-1 divide-y overflow-y-auto px-2">
          <.notice_row :for={notice <- @notices.items} notice={notice} act?={@act?} place="panel" />
        </ul>
        <div class="pt-4">
          <.link
            id="all-notices"
            navigate={~p"/notifications"}
            class={button_variant(%{variant: "outline", size: "sm"}) <> " w-full"}
          >
            All notifications
          </.link>
        </div>
      </.sheet_content>
    </.sheet>
    """
  end

  attr :notice, :map, required: true
  attr :act?, :boolean, required: true
  attr :place, :string, required: true
  slot :inner_block

  def notice_row(assigns) do
    {icon, color} = @icons[assigns.notice.kind]
    assigns = assign(assigns, icon: icon, color: color)

    ~H"""
    <li
      id={"#{@place}-notice-#{@notice.id}"}
      data-notice={@notice.kind}
      data-state={@notice.state}
      class="flex items-start gap-3 py-3"
    >
      <.lucide name={@icon} class={"mt-0.5 size-4 shrink-0 #{@color}"} />
      <div class="min-w-0 flex-1 space-y-0.5 text-sm">
        <.link navigate={@notice.path} class="block break-words underline-offset-4 hover:underline">
          <span class="font-medium">{@notice.text}</span>
          <span
            :if={@notice.state == "new"}
            class="ml-1 text-xs font-medium text-blue-700 dark:text-blue-400"
          >New</span>
          <span class="block text-muted-foreground">{name(@notice)}</span>
        </.link>
        <p class="text-xs text-muted-foreground">
          {@notice.source}, {local_time(@notice.last_at)}<span :if={@notice.count > 1} data-count>, {@notice.count} times</span>
        </p>
        <.link
          :if={@act? and @notice.rex and @notice.state != "done"}
          id={"#{@place}-rex-#{@notice.id}"}
          navigate={~p"/notifications/#{@notice.id}/rex"}
          class="inline-flex items-center gap-1 text-xs font-medium underline-offset-4 hover:underline"
        >
          <.lucide name="lucide-app-window" class="size-3.5" /> Open in the Rex app
        </.link>
        {render_slot(@inner_block)}
      </div>
      <.button
        :if={@act? and @notice.state != "done"}
        id={"#{@place}-done-#{@notice.id}"}
        variant="outline"
        size="sm"
        phx-click="notice-done"
        phx-value-id={@notice.id}
        aria-label={"Done: #{@notice.text} #{name(@notice)}"}
      >
        Done
      </.button>
    </li>
    """
  end

  defp name(%{repository: nil, title: title}), do: title

  # A notice of a repository without a ticket, for example a security finding.
  defp name(%{number: nil} = notice), do: "#{notice.repository}: #{notice.title}"

  defp name(notice) do
    number = if notice.number =~ ~r/\A\d+\z/, do: "#" <> notice.number, else: notice.number
    "#{notice.repository} #{number}: #{notice.title}"
  end
end
