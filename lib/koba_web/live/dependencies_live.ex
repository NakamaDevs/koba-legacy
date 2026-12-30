defmodule KobaWeb.DependenciesLive do
  @moduledoc "What each repository needs, and what needs it. See issue 46."
  use KobaWeb, :live_view

  alias Koba.Dependencies
  alias Koba.Projects.{Poller, Scan}

  @kinds %{
    "repository" => "Repository of the owner",
    "service" => "Service",
    "tool" => "Tool or server",
    "package" => "Packages"
  }

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Scan.subscribe()
    {:ok, assign(socket, page_title: "Dependencies", reading?: false)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    only =
      (params["repos"] || params["repo"] || "")
      |> String.split(",", trim: true)
      |> Enum.map(&String.downcase/1)

    {:noreply, socket |> assign(only: only, problems?: params["problems"] == "1") |> load()}
  end

  defp load(socket) do
    all = Dependencies.report()
    %{only: only, problems?: problems?} = socket.assigns

    shown =
      all
      |> Enum.filter(&(only == [] or String.downcase(&1.repository) in only))
      |> Enum.filter(&(!problems? or &1.problems != []))

    assign(socket,
      repositories: shown,
      problems: all |> Enum.map(&length(&1.problems)) |> Enum.sum(),
      read_at: Scan.read_at()
    )
  end

  @impl true
  def handle_info(:projects_scanned, socket),
    do: {:noreply, socket |> assign(reading?: false) |> load()}

  def handle_info(_event, socket), do: {:noreply, socket}

  @impl true
  def handle_event("read", _params, %{assigns: %{work: %{allowed?: true}}} = socket) do
    if Poller.read_now(),
      do: {:noreply, assign(socket, reading?: true)},
      else: {:noreply, put_flash(socket, :error, "This Koba reads no files of repositories.")}
  end

  def handle_event(_event, _params, socket) do
    text = KobaWeb.WorkHook.refusal(socket.assigns.work, "This page only reads here.")
    {:noreply, put_flash(socket, :error, text)}
  end

  defp kind(kind), do: @kinds[kind] || kind

  defp how(%{"how" => "named", "found_in" => file}), do: "Named by a person, and found in #{file}"
  defp how(%{"how" => "named", "file" => file}), do: "Named by a person, in #{file}"

  defp how(%{"file" => file, "files" => count}) when is_integer(count) and count > 1,
    do: "Found in #{file} and #{count - 1} more"

  defp how(%{"file" => file}), do: "Found in #{file}"

  attr :line, :map, required: true
  attr :name, :string, required: true

  defp line(assigns) do
    ~H"""
    <li class="py-3" data-kind={@line["kind"]} data-state={@line["state"]} data-how={@line["how"]}>
      <p class="flex flex-wrap items-baseline gap-x-2">
        <.link
          :if={@line["kind"] == "repository"}
          patch={~p"/dependencies?#{[repos: @name]}"}
          class="font-medium break-all underline underline-offset-4"
        >{@name}</.link>
        <span :if={@line["kind"] != "repository"} class="font-medium break-all">{@name}</span>
        <span class="text-xs text-muted-foreground">{kind(@line["kind"])}</span>
        <span
          :if={@line["state"] == "broken"}
          class="rounded-full bg-red-100 px-2 py-0.5 text-xs font-medium text-red-800 dark:bg-red-950 dark:text-red-300"
        >Problem</span>
        <span
          :if={@line["state"] == "old"}
          class="rounded-full bg-amber-100 px-2 py-0.5 text-xs font-medium text-amber-900 dark:bg-amber-950 dark:text-amber-300"
        >Old</span>
      </p>
      <p class="text-xs break-words text-muted-foreground">{how(@line)}</p>
      <p :if={@line["problem"]} class="text-sm break-words text-red-700 dark:text-red-400">
        {@line["problem"]}
      </p>
      <p :if={@line["variables"]} class="text-xs break-words text-muted-foreground">
        From the names of the variables {Enum.join(@line["variables"], ", ")}. Koba reads no value.
      </p>
      <dl
        :if={Enum.any?(Dependencies.facts(), fn {field, _} -> @line[field] end)}
        class="mt-1 grid gap-x-3 text-sm sm:grid-cols-[12rem_1fr]"
      >
        <div :for={{field, text} <- Dependencies.facts()} :if={@line[field]} class="contents">
          <dt class="text-muted-foreground">{String.capitalize(text)}</dt>
          <dd class="break-words">{@line[field]}</dd>
        </div>
      </dl>
      <p
        :if={(@line["gaps"] || []) != []}
        class="text-xs break-words text-amber-700 dark:text-amber-400"
        data-gaps
      >
        Nobody wrote: {Enum.join(@line["gaps"], ", ")}.
      </p>
      <details :if={(@line["addresses"] || []) != []} class="text-xs">
        <summary class="cursor-pointer py-1">
          {plural(length(@line["addresses"]), "address", "addresses")}
        </summary>
        <ul class="text-muted-foreground">
          <li :for={address <- @line["addresses"]} class="break-all">{address}</li>
        </ul>
      </details>
    </li>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Dependencies</h1>
        <p class="text-sm text-muted-foreground">
          What each repository needs, and what needs it. Koba finds a line in the files, or a person names
          it in <code>.koba/dependencies.json</code>
          or in <code>related</code>
          of <code>koba.json</code>.
          A guess is never shown as a fact: each line says where it comes from.
        </p>
      </div>

      <section
        id="dependency-counts"
        class="flex flex-wrap items-center gap-x-6 gap-y-2 text-sm"
        role="status"
      >
        <span><span class="font-semibold tabular-nums">{@problems}</span>
        broken or old {if @problems == 1, do: "line", else: "lines"}</span>
        <.link
          patch={if @problems?, do: ~p"/dependencies", else: ~p"/dependencies?problems=1"}
          class="inline-flex min-h-9 items-center underline underline-offset-4"
        >
          {if @problems?, do: "Show all repositories", else: "Show only the problems"}
        </.link>
        <.link
          :if={@only != []}
          patch={~p"/dependencies"}
          class="inline-flex min-h-9 items-center underline underline-offset-4"
        >All repositories</.link>
        <span class="text-muted-foreground">Files read: {local_time(@read_at)}</span>
        <.button
          :if={@work.allowed?}
          id="read-dependencies"
          size="sm"
          variant="outline"
          phx-click="read"
          disabled={@reading?}
        >
          {if @reading?, do: "Koba reads…", else: "Read the files now"}
        </.button>
      </section>

      <KobaWeb.GroupComponents.picker page={~p"/dependencies"} selected={@only} />

      <p :if={@repositories == []} class="text-sm text-muted-foreground">
        {if @problems?, do: "No repository has a problem.", else: "Koba has no read of the files yet."}
      </p>

      <.card :for={repository <- @repositories} id={"dependencies-" <> slug(repository.repository)}>
        <.card_header>
          <.card_title class="text-lg break-words">{repository.repository}</.card_title>
          <.card_description>
            {if repository.commit,
              do: "Commit #{repository.commit}, read #{local_time(repository.read_at)}.",
              else: "Koba has no read of its files. Only the lines of koba.json are here."}
            {repository.error}
          </.card_description>
        </.card_header>
        <.card_content class="grid gap-6 text-sm lg:grid-cols-2">
          <section data-list="needs">
            <h2 class="font-semibold">Needs</h2>
            <ul class="divide-y">
              <.line
                :for={line <- repository.needs}
                line={line}
                name={line["repository"] || line["name"]}
              />
            </ul>
            <p :if={repository.needs == []} class="py-2 text-muted-foreground">
              Koba found nothing outside the repository.
            </p>
            <details :if={repository.packages != []} class="border-t py-2" data-packages>
              <summary class="cursor-pointer font-medium">
                {plural(repository.packages |> Enum.map(& &1["count"]) |> Enum.sum(), "package")} in {plural(
                  length(repository.packages),
                  "lock file"
                )}
              </summary>
              <ul class="mt-1 text-muted-foreground">
                <li :for={lock <- repository.packages} class="break-words">
                  {lock["file"]}: {lock["count"]} ({lock["ecosystem"]})
                </li>
              </ul>
              <.link
                navigate={~p"/security?#{[repo: repository.repository]}"}
                class="underline underline-offset-4"
              >Their known vulnerabilities</.link>
            </details>
          </section>
          <section data-list="needed-by">
            <h2 class="font-semibold">Needed by</h2>
            <ul class="divide-y">
              <.line :for={line <- repository.needed_by} line={line} name={line["from"]} />
            </ul>
            <p :if={repository.needed_by == []} class="py-2 text-muted-foreground">
              Koba found no repository that needs this one.
            </p>
            <div :if={repository.provides != []} class="border-t py-2">
              <p class="font-medium">Provides</p>
              <ul class="text-muted-foreground">
                <li :for={line <- repository.provides} class="break-all">
                  {line["address"]}{if line["pages"] != [], do: ": " <> Enum.join(line["pages"], ", ")}
                </li>
              </ul>
            </div>
          </section>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
