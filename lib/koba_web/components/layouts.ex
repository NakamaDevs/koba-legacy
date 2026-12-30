defmodule KobaWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use KobaWeb, :html

  import KobaWeb.NoticeComponents

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :work, :map, default: nil, doc: "the agents, from `KobaWeb.WorkHook`"

  slot :inner_block, required: true

  def app(assigns) do
    server? = Koba.ServerMode.on?()
    view = assigns.work[:view]
    sections = sections(server?, assigns.work[:settings?])
    active = fn {_, _, _, views} -> view in views end

    {area, _, _, links} =
      Enum.find(sections, hd(sections), fn {_, _, _, links} ->
        Enum.any?(links, active)
      end)

    assigns =
      assign(assigns, server?: server?, view: view, sections: sections, area: area, links: links)

    ~H"""
    <a
      id="skip-nav"
      href="#content"
      class="sr-only focus:not-sr-only focus:absolute focus:z-50 focus:bg-background focus:p-3"
    >
      Skip to content
    </a>
    <header class="sticky top-0 z-30 border-b bg-background">
      <nav
        id="main-nav"
        aria-label="Main"
        class="mx-auto flex max-w-[100rem] items-center gap-1 px-3 py-1.5 text-sm sm:gap-3 sm:px-6 [&>button]:min-h-11 [&>button]:min-w-11"
      >
        <.link
          navigate={~p"/"}
          class="mr-auto flex h-11 items-center gap-2 text-base font-semibold tracking-tight sm:mr-2 lg:w-48"
        >
          <span class="hidden size-7 place-items-center rounded-lg bg-foreground text-background sm:grid">
            <.lucide name="lucide-layers" class="size-4" />
          </span>
          Koba
        </.link>
        <div
          id="daily-links"
          class="fixed inset-x-0 bottom-0 flex w-full items-center gap-1 border-t bg-background px-2 pt-1 pb-[max(.25rem,env(safe-area-inset-bottom))] sm:static sm:mr-auto sm:w-auto sm:border-0 sm:p-0"
        >
          <.link
            :for={{name, path, icon, _} <- @sections}
            navigate={path}
            aria-current={@area == name && "page"}
            class={[
              "flex min-h-12 min-w-0 flex-1 flex-col items-center justify-center gap-1 rounded-lg px-1 text-xs font-medium transition-colors sm:min-h-10 sm:flex-row sm:gap-1.5 sm:px-2 sm:text-sm",
              if(@area == name,
                do: "font-semibold text-foreground",
                else: "text-muted-foreground hover:bg-muted hover:text-foreground"
              )
            ]}
          >
            <.lucide name={icon} class="size-4 shrink-0 sm:hidden" />
            {name}
          </.link>
        </div>
        <button
          id="menu-button"
          type="button"
          popovertarget="more-pages"
          aria-controls="more-pages"
          aria-label="Go to a section"
          title="Go to a section"
          class={[button_variant(%{variant: "ghost", size: "sm"}), "h-11 gap-1 px-2"]}
        >
          <.lucide name="lucide-panel-left" class="size-4" />
          <span class="sr-only">Menu</span>
        </button>
        <div
          id="more-pages"
          popover="auto"
          class="fixed inset-auto top-14 right-[max(0.75rem,calc((100vw-97rem)/2))] m-0 max-h-[calc(100dvh-5rem)] w-[min(42rem,calc(100vw-1.5rem))] overflow-y-auto rounded-xl border bg-popover p-3 text-popover-foreground shadow-lg"
        >
          <div class="grid gap-3 sm:grid-cols-3">
            <section :for={{name, _, _, links} <- @sections}>
              <p class="px-3 py-1 text-xs font-semibold text-muted-foreground">{name}</p>
              <.link
                :for={{label, path, icon, views} <- links}
                navigate={path}
                aria-current={@view in views && "true"}
                class={[
                  "flex min-h-11 items-center gap-2 rounded-md px-3 py-2 transition-colors hover:bg-accent hover:text-accent-foreground",
                  @view in views && "bg-muted font-medium"
                ]}
              >
                <.lucide name={icon} class="size-4 shrink-0" />
                {label}
              </.link>
            </section>
          </div>
        </div>
        <.form :if={@server?} for={%{}} id="sign-out" action={~p"/sign-out"} method="post">
          <.button type="submit" variant="ghost" size="sm" class="px-2">Sign out</.button>
        </.form>
        <.notices_button :if={@work[:notices]} count={@work.notices.count} />
        <.theme_menu />
      </nav>
    </header>
    <%!-- Only in a local pilot. See `Koba.Outside`. --%>
    <div
      :if={Koba.Outside.simulated?()}
      id="simulated-banner"
      role="status"
      class="border-b border-amber-500 bg-amber-100 px-4 py-1.5 text-center text-sm font-medium text-amber-950 dark:bg-amber-950 dark:text-amber-50"
    >
      Simulated outside world. GitHub, Linear, Discord and the agents are not real.
      <.link navigate={~p"/simulator"} class="underline underline-offset-2">Open the simulator</.link>
    </div>
    <div
      id="page"
      class="mx-auto grid max-w-[100rem] grid-cols-[minmax(0,1fr)] pb-[calc(4.5rem+env(safe-area-inset-bottom))] sm:pb-0 lg:grid-cols-[13.5rem_minmax(0,1fr)]"
    >
      <aside class="hidden min-h-[calc(100dvh-4rem)] border-r bg-muted/25 lg:block">
        <nav id="context-nav" aria-label={@area} class="sticky top-20 space-y-1 px-3 py-2 text-sm">
          <p class="px-3 pb-2 text-xs font-semibold tracking-wide text-muted-foreground">{@area}</p>
          <.link
            :for={{name, path, icon, views} <- @links}
            navigate={path}
            aria-current={@view in views && "page"}
            class={[
              "flex h-10 items-center gap-2.5 rounded-lg px-3 transition-colors hover:bg-muted",
              if(@view in views,
                do: "bg-accent font-medium text-accent-foreground",
                else: "text-muted-foreground hover:text-foreground"
              )
            ]}
          >
            <.lucide name={icon} class="size-4 shrink-0" />
            {name}
          </.link>
        </nav>
      </aside>
      <div class="min-w-0">
        <main
          id="content"
          tabindex="-1"
          class="mx-auto max-w-[88rem] min-w-0 space-y-4 px-4 py-3 outline-none sm:space-y-5 sm:px-6 sm:py-6"
        >
          {render_slot(@inner_block)}
        </main>
        <footer
          :if={!@server?}
          id="koba-version"
          class="px-4 pt-2 pb-6 text-xs text-muted-foreground sm:px-6"
        >
          Koba {Koba.Release.name()}
        </footer>
      </div>
    </div>

    <.work_dialog :if={@work} work={@work} />
    <.notices_panel :if={@work[:notices]} notices={@work.notices} act?={@work.computers?} />
    <.flash_group flash={@flash} />
    """
  end

  defp sections(server?, settings?) do
    sessions =
      if server?,
        do: [],
        else: [
          {"Sessions", ~p"/sessions", "lucide-message-square",
           [KobaWeb.SessionsLive, KobaWeb.SessionLive]}
        ]

    access =
      if server?,
        do: [
          {"Sign-ins", ~p"/sign-ins", "lucide-user", [KobaWeb.SignInsLive]},
          {"Account", ~p"/account", "lucide-key-round", [KobaWeb.AccountLive]}
        ],
        else: []

    # Jido and its Studio are only on the computer of the owner.
    jido = if server?, do: [], else: [{"Jido", ~p"/jido", "lucide-activity", [KobaWeb.JidoLive]}]

    agent = [KobaWeb.AgentsLive]

    # Only in a local pilot.
    simulator =
      if Koba.Outside.simulated?(),
        do: [{"Simulator", ~p"/simulator", "lucide-flask-conical", [KobaWeb.SimulatorLive]}],
        else: []

    [
      {"Work", ~p"/", "lucide-layers",
       [
         {"Overview", ~p"/", "lucide-layout-dashboard", [KobaWeb.HomeLive]},
         {"Day", ~p"/day", "lucide-calendar-check", [KobaWeb.DayLive]},
         {"Tickets", ~p"/tickets", "lucide-circle-dot",
          [KobaWeb.TicketsLive, KobaWeb.TicketLive]},
         {"Plan", ~p"/plan", "lucide-notebook-pen", [KobaWeb.PlanLive]},
         {"People", ~p"/people", "lucide-users", [KobaWeb.PeopleLive]},
         {"Outbox", ~p"/outbox", "lucide-send", [KobaWeb.OutboxLive]},
         {"Inbox", ~p"/inbox", "lucide-inbox", [KobaWeb.InboxLive]},
         {"Queue & runs", ~p"/agents", "lucide-list-todo", if(settings?, do: [], else: agent)}
       ]},
      {"Tasks", ~p"/tasks", "lucide-list-checks",
       [
         {"Schedules", ~p"/tasks", "lucide-clock", [KobaWeb.TasksLive, KobaWeb.TaskLive]},
         {"Triage", ~p"/triage", "lucide-stethoscope", [KobaWeb.TriageLive]},
         {"Repository tasks", ~p"/repository-tasks", "lucide-terminal",
          [KobaWeb.RepositoryTasksLive]},
         {"Missing fields", ~p"/fields", "lucide-tags", [KobaWeb.FieldsLive]}
       ]},
      # What ended: the releases, the saved transcripts, and the reviews of the runs (#120).
      {"History", ~p"/releases", "lucide-archive",
       [{"Releases", ~p"/releases", "lucide-tag", [KobaWeb.ReleasesLive]}] ++
         sessions ++
         [
           {"Review of the runs", ~p"/runs-review", "lucide-repeat", [KobaWeb.RunsReviewLive]},
           {"Slow delivery", ~p"/slow", "lucide-gauge", [KobaWeb.SlowLive]}
         ]},
      {"Settings", ~p"/settings", "lucide-settings-2",
       [
         {"All settings", ~p"/settings", "lucide-settings", [KobaWeb.SettingsLive]},
         {"Projects", ~p"/projects", "lucide-list-checks", [KobaWeb.ProjectsLive]},
         {"Repositories", ~p"/repositories", "lucide-folder-git-2", [KobaWeb.RepositoriesLive]},
         {"Map", ~p"/map", "lucide-network", [KobaWeb.MapLive]},
         {"Dependencies", ~p"/dependencies", "lucide-link", [KobaWeb.DependenciesLive]},
         {"Security", ~p"/security", "lucide-lock", [KobaWeb.SecurityLive]},
         {"Execution", ~p"/agents?view=settings", "lucide-bot",
          if(settings?, do: agent, else: [])},
         {"Steps", ~p"/steps", "lucide-workflow", [KobaWeb.StepsLive]},
         {"Comparisons", ~p"/comparisons", "lucide-scale", [KobaWeb.SandboxLive]},
         {"Memory", ~p"/memory", "lucide-brain", [KobaWeb.MemoryLive]},
         {"Models", ~p"/models", "lucide-boxes", [KobaWeb.ModelsLive]},
         {"Notifications", ~p"/notifications", "lucide-bell",
          [KobaWeb.NoticesLive, KobaWeb.NoticeLive]}
       ] ++
         jido ++
         [{"Accounts", ~p"/accounts", "lucide-user-plus", [KobaWeb.AccountsLive]}] ++
         access ++ simulator},
      {"Computers", ~p"/computers", "lucide-monitor",
       [
         {"Computers", ~p"/computers", "lucide-monitor",
          [KobaWeb.ComputersLive, KobaWeb.ComputerLive]}
       ]}
    ]
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite" class="fixed top-4 right-4 z-50 w-80 space-y-2 sm:w-96">
      <%!-- `assets/js/stale.js` shows it while the page has no connection to Koba (#135). --%>
      <div
        id="stale-data"
        phx-update="ignore"
        role="alert"
        hidden
        class="rounded-lg border-2 border-amber-500 bg-amber-50 p-3 text-sm text-amber-950 shadow-lg dark:bg-amber-950 dark:text-amber-50"
      >
        <p class="flex items-center gap-2 font-semibold">
          <.lucide name="lucide-wifi-off" class="size-4 shrink-0" /> Stale data
        </p>
        <p class="mt-1">
          This page has no connection to Koba, so it shows old data. Last good read: <time data-stale-time>not known</time>. Do not act on it. The page connects again by itself.
        </p>
      </div>
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title="We can't find the internet"
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect
        <.lucide name="lucide-refresh-cw" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title="Something went wrong!"
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect
        <.lucide name="lucide-refresh-cw" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Selects the light, dark, or system theme.

  The script in root.html.heex applies the theme and keeps the selection.
  """
  def theme_menu(assigns) do
    ~H"""
    <.dropdown_menu id="theme-menu">
      <.dropdown_menu_trigger
        class={button_variant(%{variant: "ghost", size: "icon"}) <> " min-h-11 min-w-11"}
        aria-label="Select a theme"
      >
        <.lucide name="lucide-sun" class="dark:hidden" />
        <.lucide name="lucide-moon" class="hidden dark:block" />
      </.dropdown_menu_trigger>
      <.dropdown_menu_content align="end">
        <.dropdown_menu_item
          :for={theme <- ~w(light dark system)}
          value={theme}
          on-select={JS.dispatch("phx:set-theme", detail: %{theme: theme})}
        >
          {String.capitalize(theme)}
        </.dropdown_menu_item>
      </.dropdown_menu_content>
    </.dropdown_menu>
    """
  end
end
