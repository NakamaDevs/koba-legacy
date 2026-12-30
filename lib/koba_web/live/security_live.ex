defmodule KobaWeb.SecurityLive do
  @moduledoc "The known vulnerabilities of the packages of each repository, with the source and the time of each read. See issue 89."
  use KobaWeb, :live_view

  alias Koba.Projects.{Poller, Scan}
  alias Koba.Security

  @sources %{"osv" => "OSV", "dependabot" => "Dependabot alerts of GitHub"}

  @colors %{
    "critical" => "bg-red-700 text-white",
    "high" => "bg-red-100 text-red-800 dark:bg-red-950 dark:text-red-300",
    "medium" => "bg-amber-100 text-amber-900 dark:bg-amber-950 dark:text-amber-300",
    "low" => "bg-slate-200 text-slate-800 dark:bg-slate-700 dark:text-slate-100",
    "unknown" => "border border-dashed text-muted-foreground"
  }

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Security.subscribe()
      Scan.subscribe()
    end

    {:ok, assign(socket, page_title: "Security", reading?: false)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    only = if is_binary(params["repo"]) and params["repo"] != "", do: params["repo"]
    {:noreply, socket |> assign(only: only) |> load()}
  end

  defp load(socket) do
    all = Security.report()
    only = socket.assigns.only

    shown =
      if only,
        do: Enum.filter(all, &(String.downcase(&1.repository) == String.downcase(only))),
        else: all

    assign(socket,
      repositories: Enum.sort_by(shown, &{&1.findings == [], String.downcase(&1.repository)}),
      count: all |> Enum.map(&length(&1.findings)) |> Enum.sum(),
      with_findings: Enum.count(all, &(&1.findings != [])),
      last_good: Security.last_good()
    )
  end

  @impl true
  def handle_info(:security_read, socket),
    do: {:noreply, socket |> assign(reading?: false) |> load()}

  def handle_info(:projects_scanned, socket), do: {:noreply, load(socket)}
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

  defp source(name), do: @sources[name] || name
  defp color(severity), do: @colors[severity] || @colors["unknown"]

  # A repository with no good read has no answer, so the page does not say "no known problem".
  defp read?(repository), do: Enum.any?(repository.reads, & &1.good_at)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Security</h1>
        <p class="text-sm text-muted-foreground">
          The known vulnerabilities of the packages in the lock files of each repository. This page can say
          "no known problem in the sources read at this time". It never says that a repository is secure.
        </p>
      </div>

      <section
        id="security-counts"
        class="flex flex-wrap items-center gap-x-6 gap-y-2 text-sm"
        role="status"
      >
        <span>
          <span class="font-semibold tabular-nums">{@count}</span>
          open {if @count == 1, do: "finding", else: "findings"} in {plural(
            @with_findings,
            "repository",
            "repositories"
          )}
        </span>
        <span class="text-muted-foreground">
          Last good read of OSV for all repositories: {if @last_good,
            do: local_time(@last_good),
            else: "not known"}
        </span>
        <.button
          :if={@work.allowed?}
          id="read-security"
          size="sm"
          variant="outline"
          phx-click="read"
          disabled={@reading?}
        >
          {if @reading?, do: "Koba reads…", else: "Read now"}
        </.button>
        <.link :if={@only} patch={~p"/security"} class="underline underline-offset-4">All repositories</.link>
      </section>

      <.alert :if={@repositories == []} id="no-security-read">
        <.lucide name="lucide-info" />
        <.alert_title>Koba has no read of the files yet</.alert_title>
        <.alert_description>
          Koba reads the lock files of each repository with a clone on this computer. The first read starts
          after the first read of the workspace.
        </.alert_description>
      </.alert>

      <.card :for={repository <- @repositories} id={"security-" <> slug(repository.repository)}>
        <.card_header>
          <.card_title class="text-lg break-words">
            <.link patch={~p"/security?#{[repo: repository.repository]}"}>{repository.repository}</.link>
          </.card_title>
          <.card_description>
            {plural(repository.packages, "package")} in {plural(length(repository.locks), "lock file")}, commit {repository.commit ||
              "not known"}, read {local_time(repository.scanned_at)}.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4 text-sm">
          <p :if={repository.error} class="text-amber-700 dark:text-amber-400">
            Not known. {repository.error}
          </p>

          <p :if={repository.findings == [] and read?(repository)} data-no-finding class="font-medium">
            No known problem in the sources read at this time.
          </p>
          <p
            :if={repository.findings == [] and !read?(repository) and !repository.error}
            class="text-amber-700 dark:text-amber-400"
          >
            Not known. No source has a good read for this repository yet.
          </p>

          <div :if={repository.findings != []} class="overflow-x-auto">
            <table class="w-full min-w-[40rem] text-left">
              <thead>
                <tr class="border-b text-xs text-muted-foreground">
                  <th scope="col" class="py-2 pr-3 font-medium">Package</th>
                  <th scope="col" class="px-3 py-2 font-medium">Advisory</th>
                  <th scope="col" class="px-3 py-2 font-medium">Severity</th>
                  <th scope="col" class="px-3 py-2 font-medium">First good version</th>
                  <th scope="col" class="px-3 py-2 font-medium">Sources</th>
                </tr>
              </thead>
              <tbody class="divide-y">
                <tr
                  :for={finding <- repository.findings}
                  id={"finding-#{finding.id}"}
                  data-advisory={finding.advisory}
                >
                  <td class="py-2 pr-3 align-top break-words">
                    <span class="font-medium">{finding.package}</span> {finding.version}
                    <span class="block text-xs text-muted-foreground">{finding.ecosystem}{finding.file &&
                      ", " <> finding.file}</span>
                  </td>
                  <td class="px-3 py-2 align-top break-words">
                    <a
                      :if={finding.url}
                      href={finding.url}
                      rel="noreferrer"
                      class="font-medium underline underline-offset-4"
                    >{finding.advisory}</a>
                    <span :if={!finding.url} class="font-medium">{finding.advisory}</span>
                    <span class="block text-xs text-muted-foreground">{finding.summary}</span>
                    <span :if={length(finding.ids) > 1} class="block text-xs text-muted-foreground">Also: {Enum.join(
                      finding.ids -- [finding.advisory],
                      ", "
                    )}</span>
                  </td>
                  <td class="px-3 py-2 align-top">
                    <span class={[
                      "inline-block rounded-full px-2 py-0.5 text-xs font-medium",
                      color(finding.severity)
                    ]}>{finding.severity}</span>
                    <span
                      :if={finding.malicious}
                      class="block text-xs font-medium text-red-700 dark:text-red-400"
                    >A malicious package</span>
                    <span
                      :if={finding.exploited}
                      class="block text-xs font-medium text-red-700 dark:text-red-400"
                    >In use now, as CISA says</span>
                  </td>
                  <td class="px-3 py-2 align-top">{finding.fixed || "not known"}</td>
                  <td class="px-3 py-2 align-top">
                    {Enum.map_join(finding.sources, ", ", &source/1)}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>

          <div :if={repository.not_checked != []} data-not-checked>
            <p class="font-medium">Not checked</p>
            <ul class="text-muted-foreground">
              <li :for={lock <- repository.not_checked} class="break-words">
                {lock["file"]}: {lock["error"]}
              </li>
            </ul>
          </div>

          <p
            :if={repository.private > 0}
            class="text-muted-foreground"
            data-left-out={repository.private}
          >
            {plural(repository.private, "package is", "packages are")} not from a public registry. Koba sent no name of them to a public service, so no source checked them.
          </p>

          <ul class="space-y-1 border-t pt-3 text-xs text-muted-foreground" data-reads>
            <li :for={read <- repository.reads} data-source={read.source}>
              <span class="font-medium text-foreground">{source(read.source)}</span>:
              last good read {if read.good_at, do: local_time(read.good_at), else: "none"}.
              <span :if={read.error} class="text-amber-700 dark:text-amber-400">
                Not known now: {read.error} Last try {local_time(read.tried_at)}.
              </span>
            </li>
            <li :if={repository.reads == []}>No source has a read yet.</li>
          </ul>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
