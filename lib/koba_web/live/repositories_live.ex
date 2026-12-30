defmodule KobaWeb.RepositoriesLive do
  use KobaWeb, :live_view

  alias Koba.{Observer, Workspace}
  alias Koba.Setup.Preview
  alias Koba.Workspaces.Registry

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Workspace.subscribe()
      Observer.subscribe()
    end

    {:ok, socket |> assign(page_title: "Repositories", selected: []) |> load() |> reset_preview()}
  end

  @impl true
  def handle_info(:workspace_observed, socket) do
    fields = socket.assigns.preview_form.params
    {:noreply, socket |> load() |> preview_form(fields)}
  end

  def handle_info(:observed, socket), do: {:noreply, assign(socket, counts: Observer.counts())}

  @impl true
  def handle_event("select", %{"repository" => name}, socket) do
    selected = socket.assigns.selected
    selected = if name in selected, do: List.delete(selected, name), else: selected ++ [name]
    {:noreply, assign(socket, selected: selected)}
  end

  # A server starts no program and changes nothing there. See `docs/specs/k36-sign-in-to-the-server.md`.
  def handle_event("review-now", _params, %{assigns: %{work: %{server?: true}}} = socket),
    do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  # A review of only the Linear projects of this repository. See `Koba.Tasks.review_now/1`.
  def handle_event("review-now", %{"repository" => name}, socket) do
    case Koba.Tasks.review_now(name) do
      {:ok, :started} ->
        {:noreply, put_flash(socket, :info, "The review of #{name} started")}

      {:ok, :queued} ->
        {:noreply, put_flash(socket, :info, "The review of #{name} waits for its turn")}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event(event, params, socket)
      when event in ["preview", "edit-preview", "clear-preview"] do
    if setup?(socket.assigns.work) do
      fields = Map.get(params, "preview", %{})
      fields = if is_map(fields), do: fields, else: %{}

      name =
        if is_binary(fields["repository"]),
          do: String.slice(fields["repository"], 0, 180),
          else: ""

      path = if is_binary(fields["path"]), do: String.slice(fields["path"], 0, 1001), else: ""
      path = if params["_target"] == ["preview", "repository"], do: "", else: path
      fields = %{"repository" => name, "path" => path}

      case event do
        "clear-preview" ->
          {:noreply, reset_preview(socket)}

        "edit-preview" ->
          {:noreply, preview_form(socket, fields)}

        "preview" ->
          socket = preview_form(socket, fields)

          case Preview.build(socket.assigns.report, fields) do
            {:ok, preview} -> {:noreply, assign(socket, :preview, preview)}
            {:error, reason} -> {:noreply, assign(socket, :preview_error, reason)}
          end
      end
    else
      message =
        KobaWeb.WorkHook.refusal(
          socket.assigns.work,
          "Open setup on the computer with the workspace file."
        )

      {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("workspace-repository", params, socket) do
    fields = params["workspace_repository"]

    if setup?(socket.assigns.work) and is_map(fields) do
      id = fields["id"]
      version = fields["version"]
      root = fields["root"]
      name = fields["repository"]

      result =
        with true <- is_binary(id) and is_binary(version) and is_binary(root) and is_binary(name),
             {:ok, registry} <- Registry.load(registry_path()),
             {:ok, snapshot} <- Registry.pin(registry, id),
             true <- Enum.any?(snapshot.roots, &(&1["name"] == root and local_root?(&1))),
             {:ok, preview} <-
               Preview.build(socket.assigns.report, %{"repository" => name, "path" => ""}),
             {:ok, entry} <- Jason.decode(preview.json),
             do:
               Registry.put_repository(registry_path(), id, version, Map.put(entry, "root", root))

      case result do
        {:ok, _version} ->
          {:noreply, socket |> load() |> put_flash(:info, "Saved a new workspace version.")}

        _ ->
          {:noreply,
           socket
           |> load()
           |> put_flash(
             :error,
             "The registry was not changed. Check the repository, root and version."
           )}
      end
    else
      message =
        KobaWeb.WorkHook.refusal(socket.assigns.work, "Open settings on the workspace computer.")

      {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp registry_path, do: Registry.path(Application.fetch_env!(:koba, :workspace))

  defp registry_preview(report) do
    root = %{
      "node" => "local",
      "name" => "main",
      "path" => Application.fetch_env!(:koba, :workspace) |> Path.expand()
    }

    case Registry.load(registry_path()) do
      {:ok, registry} -> registry_view(registry, report, root)
      {:error, :not_found} -> registry_view(Registry.empty(), report, root)
      _ -> %{error: true, preview: nil, workspaces: []}
    end
  end

  defp registry_view(registry, report, root) do
    preview =
      case Registry.preview_import(registry, report.config, root) do
        {:ok, value} -> value
        _ -> nil
      end

    workspaces =
      for workspace <- registry["workspaces"] do
        case Registry.pin(registry, workspace["id"]) do
          {:ok, snapshot} ->
            %{
              id: workspace["id"],
              name: workspace["name"],
              role: workspace["role"],
              snapshot: snapshot,
              local_roots: Enum.filter(snapshot.roots, &local_root?/1)
            }

          _ ->
            %{
              id: workspace["id"],
              name: workspace["name"],
              role: workspace["role"],
              snapshot: nil,
              local_roots: []
            }
        end
      end

    %{error: false, preview: preview, workspaces: workspaces}
  end

  defp local_root?(root),
    do:
      root["node"] == "local" and
        root["path"] == Path.expand(Application.fetch_env!(:koba, :workspace))

  defp setup?(work), do: work.local? and not work.server? and is_nil(Workspace.config_text())

  defp reset_preview(socket), do: preview_form(socket, %{"repository" => "", "path" => ""})

  defp preview_form(socket, fields) do
    assign(socket,
      preview_form: to_form(fields, as: :preview),
      preview_paths: Preview.clones(socket.assigns.report, fields["repository"]),
      preview: nil,
      preview_error: nil
    )
  end

  defp load(socket),
    do:
      assign(socket,
        report: Workspace.report(),
        config_name: Workspace.config_name(),
        counts: Observer.counts(),
        registry:
          if(setup?(socket.assigns.work), do: registry_preview(Workspace.report()), else: nil)
      )

  defp linear_count(_counts, %{linear_projects: []}), do: nil

  defp linear_count(counts, row) do
    case counts[String.downcase(row.repository)] do
      nil -> nil
      count -> count.linear
    end
  end

  # A folder and a repository that is only on GitHub can have the same name.
  defp id(%{path: nil, name: name}), do: "github-" <> name
  defp id(%{path: "."}), do: "repository-root"
  defp id(%{path: path}), do: "repository-" <> String.replace(path, ~r/[^\w-]/, "-")

  defp date(nil), do: "none"
  defp date(time), do: Calendar.strftime(time, "%Y-%m-%d")

  attr :id, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :value, :integer, required: true

  defp total(assigns) do
    ~H"""
    <.card id={@id}>
      <.card_content class="p-4">
        <p class="flex items-center gap-2 text-sm text-muted-foreground">
          <.lucide name={@icon} /> {@label}
        </p>
        <p class="mt-1 text-2xl font-semibold tracking-tight">{@value}</p>
      </.card_content>
    </.card>
    """
  end

  attr :row, :map, required: true

  # Each chart has its own scale: one busy repository would flatten all others.
  defp activity(assigns) do
    days = assigns.row.days
    top = days |> Enum.map(&elem(&1, 1)) |> Enum.max()
    assigns = assign(assigns, bars: Enum.with_index(days), top: top)

    ~H"""
    <svg
      :if={@top > 0}
      viewBox="0 0 120 24"
      class="h-6 w-30"
      role="img"
      aria-label={"Commits on each of the last 30 days in #{@row.name}. The highest day has #{@top}."}
    >
      <g :for={{{day, count}, index} <- @bars}>
        <rect
          :if={count > 0}
          x={index * 4}
          y={24 - max(2, 24 * count / @top)}
          width="3"
          height={max(2, 24 * count / @top)}
          rx="1"
          class="fill-chart-2"
        />
        <rect x={index * 4} y="0" width="4" height="24" fill="transparent">
          <title>{day}: {plural(count, "commit")}</title>
        </rect>
      </g>
    </svg>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Repositories</h1>
        <p class="text-sm text-muted-foreground">
          Last read of the disk: {read_time(@report.local_read_at)}. Last good read of GitHub: {read_time(
            @report.github_read_at
          )}.
        </p>
      </div>

      <.config_notice error={@report.config_error} />

      <details
        :if={setup?(@work)}
        id="repository-setup"
        phx-mounted={JS.ignore_attributes("open")}
        class="rounded-xl border bg-card text-card-foreground shadow-sm"
      >
        <summary class="cursor-pointer rounded-xl px-5 py-4 font-semibold focus-visible:ring-2 focus-visible:ring-ring">
          Set up a repository
        </summary>
        <div class="space-y-4 px-5 pb-5 text-sm">
          <p class="text-muted-foreground">
            Check one entry for {@config_name}. This preview saves nothing.
          </p>
          <.form
            for={@preview_form}
            id="preview-form"
            phx-change="edit-preview"
            phx-submit="preview"
            class="flex flex-wrap items-end gap-3"
          >
            <div class="min-w-0 flex-auto basis-56 space-y-1">
              <label for="preview-repository" class="font-medium">Repository</label>
              <.input
                id="preview-repository"
                field={@preview_form[:repository]}
                list="repository-names"
                maxlength="180"
                placeholder="owner/name"
                autocomplete="off"
                autocapitalize="off"
                class="h-11 text-base"
              />
              <datalist id="repository-names">
                <option :for={name <- Preview.names(@report)} value={name}></option>
              </datalist>
            </div>
            <div :if={@preview_paths != []} class="min-w-0 flex-auto basis-44 space-y-1">
              <label for="preview-path" class="font-medium">Clone in this workspace</label>
              <select
                id="preview-path"
                name={@preview_form[:path].name}
                class="h-11 w-full rounded-md border border-input bg-background px-3 text-base"
              >
                <option value="" selected={@preview_form[:path].value == ""}>
                  {if length(@preview_paths) > 1,
                    do: "Let Koba select a clone",
                    else: "Use the only clone"}
                </option>
                <option
                  :for={path <- @preview_paths}
                  value={path}
                  selected={@preview_form[:path].value == path}
                >
                  {path}
                </option>
              </select>
            </div>
            <div class="flex flex-wrap gap-2">
              <.button id="preview-submit" type="submit" class="h-11">Preview</.button>
              <.button
                id="preview-clear"
                type="button"
                variant="outline"
                class="h-11"
                phx-click="clear-preview"
              >Clear</.button>
            </div>
          </.form>
          <p :if={@preview_error} id="preview-error" role="alert" class="text-destructive">
            {@preview_error}
          </p>
          <div :if={@preview} id="preview-result" class="min-w-0 space-y-3" role="status">
            <p id="preview-next" class="[overflow-wrap:anywhere]">
              {if @preview.existing?,
                do: "Replace the existing entry after review.",
                else: "Add this entry to the repositories list after review."}
              <span :if={!@preview.local?}>First clone the repository in this workspace. Check the preview again.</span>
              <span :if={@preview.local?}>Check the detected settings with <code>mix koba.setup --repository {@preview.repository} --dry-run</code>.</span>
            </p>
            <p
              :if={@preview.reason}
              id="preview-reason"
              class="text-muted-foreground [overflow-wrap:anywhere]"
            >
              {@preview.reason} Select another clone in the list to change this.
            </p>
            <dl
              id="preview-facts"
              class="grid gap-x-4 gap-y-1 sm:grid-cols-[9rem_minmax(0,1fr)] [overflow-wrap:anywhere]"
            >
              <dt class="font-medium">Workspace</dt>
              <dd id="preview-workspace">{@preview.facts.workspace}</dd>
              <dt class="font-medium">Clone</dt>
              <dd id="preview-clone">
                {@preview.facts.clone || "No clone in this workspace"}
              </dd>
              <dt class="font-medium">Tracker</dt>
              <dd id="preview-tracker">
                {if @preview.facts.tracker == [],
                  do: "No tracker",
                  else: Enum.join(@preview.facts.tracker, ", ")}
              </dd>
              <dt class="font-medium">Default branch</dt>
              <dd id="preview-branch">
                <span :if={@preview.facts.default_branch}>
                  {@preview.facts.default_branch}, {@preview.facts.branch_source}
                </span>
                <span :if={!@preview.facts.default_branch}>Not known</span>
              </dd>
              <dt class="font-medium">Workflow</dt>
              <dd id="preview-workflow">
                {@preview.facts.workflow} ({@preview.facts.workflow_source})
              </dd>
              <dt class="font-medium">Missing inputs</dt>
              <dd id="preview-missing">
                <span :if={@preview.facts.missing == []}>Nothing is missing.</span>
                <ul :if={@preview.facts.missing != []} class="list-disc pl-4">
                  <li :for={line <- @preview.facts.missing}>{line}</li>
                </ul>
              </dd>
            </dl>
            <p class="text-muted-foreground">The entry for the settings file:</p>
            <pre
              id="preview-json"
              tabindex="0"
              class="rounded-md bg-muted p-4 text-xs whitespace-pre-wrap [overflow-wrap:anywhere]"
            >{@preview.json}</pre>
            <.button
              type="button"
              id="preview-copy"
              class="h-11"
              variant="outline"
              phx-click={JS.dispatch("koba:copy-entry")}
            >Copy entry</.button>
            <span id="preview-copied" class="ml-2 text-muted-foreground"></span>
          </div>
        </div>
      </details>

      <.card :if={@registry} id="workspace-import-preview">
        <.card_content class="space-y-4 p-5">
          <div>
            <h2 class="font-semibold">Workspace registry</h2>
            <p class="text-sm text-muted-foreground">
              Preview only. This registry does not isolate active work.
            </p>
          </div>
          <p :if={@registry.error} role="alert" class="text-sm text-destructive">
            The local registry is not valid. Check it before you change it.
          </p>
          <div :if={@registry.preview} id="workspace-import-counts" class="text-sm">
            <p>Workspace ID: {@registry.preview.workspace_id}</p>
            <p>Node: local. Root: main.</p>
            <p>
              Repositories: {@registry.preview.repositories}. Duplicates: {@registry.preview.duplicates}. Root conflicts: {@registry.preview.root_conflicts}.
            </p>
            <p :for={name <- @registry.preview.duplicate_names}>Duplicate repository: {name}</p>
            <p :for={conflict <- @registry.preview.conflicts}>
              Root conflict: {conflict.workspace_id}, {conflict.node}, {conflict.root}.
            </p>
          </div>
          <p class="text-sm text-muted-foreground">
            Use <code>mix koba.workspaces</code>
            to create or validate the local registry. To edit it here, use
            <code>.koba/workspaces/registry.json</code>
            in this workspace. Its directory must be private.
          </p>
          <div
            :for={workspace <- @registry.workspaces}
            class="space-y-3 rounded-lg border p-4"
            id={"workspace-#{workspace.id}"}
          >
            <p class="font-medium">{workspace.name} · {workspace.id} · {workspace.role}</p>
            <p :if={!workspace.snapshot} class="text-sm">
              No configuration version. Use the CLI to add one.
            </p>
            <div :if={workspace.snapshot} class="space-y-3">
              <p class="text-sm">Version: {workspace.snapshot.version}</p>
              <p :for={root <- workspace.snapshot.roots} class="text-sm">
                Node: {root["node"]}. Root: {root["name"]}.
              </p>
              <p :for={repo <- workspace.snapshot.repositories} class="text-sm">
                {repo["repository"]} · {repo["root"]}
              </p>
              <.form
                :if={workspace.local_roots != [] and workspace.role in ["owner", "editor"]}
                for={to_form(%{}, as: :workspace_repository)}
                id={"workspace-repository-#{workspace.id}"}
                phx-submit="workspace-repository"
                class="flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="workspace_repository[id]" value={workspace.id} />
                <input
                  type="hidden"
                  name="workspace_repository[version]"
                  value={workspace.snapshot.version}
                />
                <div>
                  <label for={"workspace-repo-name-#{workspace.id}"} class="text-sm">Repository</label>
                  <.input
                    id={"workspace-repo-name-#{workspace.id}"}
                    name="workspace_repository[repository]"
                    placeholder="owner/name"
                    required
                  />
                </div>
                <div>
                  <label for={"workspace-repo-root-#{workspace.id}"} class="text-sm">Named root</label>
                  <select
                    id={"workspace-repo-root-#{workspace.id}"}
                    name="workspace_repository[root]"
                    class="h-11 w-full rounded-md border border-input bg-background px-3 text-base"
                    required
                  >
                    <option :for={root <- workspace.local_roots} value={root["name"]}>
                      {root["name"]}
                    </option>
                  </select>
                </div>
                <.button type="submit">Save repository</.button>
              </.form>
            </div>
          </div>
        </.card_content>
      </.card>

      <.alert :if={@report.no_owners?} id="no-owners">
        <.lucide name="lucide-circle-exclamation-point" />
        <.alert_title>No GitHub account is set</.alert_title>
        <.alert_description>
          Koba reads no account of GitHub. Write its name in the list "github_owners" of {@config_name}, and start
          Koba again.
        </.alert_description>
      </.alert>

      <.alert :if={@report.local_read_at == nil} id="first-read">
        <.lucide name="lucide-loader" />
        <.alert_title>Koba reads your repositories for the first time</.alert_title>
        <.alert_description>
          This takes about a minute. The page shows them when they are ready.
        </.alert_description>
      </.alert>

      <div class="grid grid-cols-2 gap-4 lg:grid-cols-5">
        <.total
          id="total-repositories"
          icon="lucide-folder-git-2"
          label="Repositories"
          value={@report.totals.repositories}
        />
        <.total
          id="total-active"
          icon="lucide-activity"
          label="Active, 30 days"
          value={@report.totals.active}
        />
        <.total
          id="total-commits"
          icon="lucide-git-commit-horizontal"
          label="Commits, 30 days"
          value={@report.totals.commits}
        />
        <.total
          id="total-issues"
          icon="lucide-circle-dot"
          label="GitHub issues"
          value={@report.totals.issues}
        />
        <.total
          id="total-pulls"
          icon="lucide-git-pull-request"
          label="Open pull requests"
          value={@report.totals.pulls}
        />
      </div>

      <.card id="repositories">
        <.card_header>
          <div class="flex min-h-9 items-center justify-between gap-4">
            <.card_title class="text-lg">Most active first</.card_title>
            <.link
              :if={@selected != []}
              id="open-selection"
              navigate={tickets_path(@selected)}
              class={button_variant(%{size: "sm"})}
            >
              Tickets of {plural(length(@selected), "repository", "repositories")}
            </.link>
          </div>
          <.card_description>
            Select a name to see its tickets in Koba, or right-click it for all options. A child
            repository is below its parent. Each activity chart has its own scale.
          </.card_description>
        </.card_header>
        <.card_content class="overflow-x-auto">
          <.table class="[&_th]:px-2 [&_td]:px-2">
            <.table_header>
              <.table_row>
                <.table_head>Repository</.table_head>
                <.table_head>Activity, 30 days</.table_head>
                <.table_head class="text-right">Commits</.table_head>
                <.table_head class="text-right">GitHub</.table_head>
                <.table_head class="text-right">Linear</.table_head>
                <.table_head class="text-right whitespace-nowrap">Pull requests</.table_head>
                <.table_head class="text-right">Worktrees</.table_head>
                <.table_head class="whitespace-nowrap">Last activity</.table_head>
              </.table_row>
            </.table_header>
            <.table_body id="repository-rows" phx-hook="RepositoryMenu">
              <.table_row :for={row <- @report.repositories} id={id(row)}>
                <.table_cell class="py-3">
                  <div
                    class="flex items-center gap-2 whitespace-nowrap"
                    style={"padding-left: #{row.depth * 1.25}rem"}
                  >
                    <.checkbox
                      :if={row.repository}
                      value={row.repository in @selected}
                      phx-click="select"
                      phx-value-repository={row.repository}
                      aria-label={"Select #{row.name}"}
                    />
                    <.lucide
                      name={if row.depth == 0, do: "lucide-folder-tree", else: "lucide-folder-git-2"}
                      class="text-muted-foreground"
                    />
                    <.link
                      :if={row.repository}
                      navigate={tickets_path([row.repository])}
                      class="font-medium hover:underline"
                      data-koba={tickets_path([row.repository])}
                      data-github={row.url}
                    >
                      {row.name}
                    </.link>
                    <span :if={!row.repository} class="font-medium">{row.name}</span>
                    <.link
                      :if={row.repository}
                      navigate={tickets_path([row.repository])}
                      class="text-muted-foreground hover:text-foreground"
                      aria-label={"Tickets of #{row.name} in Koba"}
                      title="Tickets in Koba"
                    >
                      <.lucide name="lucide-list-checks" />
                    </.link>
                    <.link
                      :if={
                        @work.local? && row.repository && row.path && !@report.config_error &&
                          Koba.Config.find(@report.config, row.repository)
                      }
                      navigate={~p"/models?#{[repo: row.repository]}"}
                      class="text-sm text-muted-foreground hover:underline"
                    >
                      Models
                    </.link>
                    <button
                      :if={
                        @work.local? && row.repository && !@report.config_error &&
                          Koba.Config.linear_projects(@report.config, row.repository) != []
                      }
                      type="button"
                      id={"review-now-" <> id(row)}
                      phx-click="review-now"
                      phx-value-repository={row.repository}
                      class="text-sm text-muted-foreground hover:underline"
                    >
                      Review now
                    </button>
                    <a
                      :if={row.url}
                      href={row.url}
                      class="text-muted-foreground hover:text-foreground"
                      aria-label={"#{row.name} on GitHub"}
                      title="Open on GitHub"
                    >
                      <.lucide name="lucide-external-link" />
                    </a>
                    <.badge :if={row.submodule?} variant="outline">submodule</.badge>
                    <.badge :if={row.meta?} variant="outline">meta</.badge>
                    <.badge :if={length(row.linear_projects) > 1} variant="outline">
                      {length(row.linear_projects)} Linear projects
                    </.badge>
                    <.badge :if={!row.local?} variant="outline">GitHub only</.badge>
                    <.badge :if={row.archived?} variant="outline">archived</.badge>
                  </div>
                </.table_cell>
                <.table_cell class="py-3"><.activity row={row} /></.table_cell>
                <.table_cell data-column="commits" class="py-3 text-right tabular-nums">
                  {row.commits}
                </.table_cell>
                <.table_cell data-column="issues" class="py-3 text-right tabular-nums">
                  {row.issues || "–"}
                </.table_cell>
                <.table_cell
                  data-column="linear"
                  class="py-3 text-right tabular-nums"
                  title={project_names(row.linear_projects)}
                >
                  {linear_count(@counts, row) || "–"}
                </.table_cell>
                <.table_cell data-column="pulls" class="py-3 text-right tabular-nums">
                  {row.pulls || "–"}
                </.table_cell>
                <.table_cell data-column="worktrees" class="py-3 text-right tabular-nums">
                  {row.worktrees || "–"}
                </.table_cell>
                <.table_cell class="py-3 whitespace-nowrap text-muted-foreground">
                  {date(row.last_activity)}
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </.card_content>
      </.card>

      <div
        id="repository-menu"
        popover="manual"
        phx-update="ignore"
        role="menu"
        class="fixed m-0 w-48 rounded-md border bg-popover p-1 text-sm text-popover-foreground shadow-md"
      >
        <a
          :for={
            {target, icon, text} <- [
              {"koba", "lucide-list-checks", "Tickets in Koba"},
              {"github", "lucide-external-link", "Open on GitHub"}
            ]
          }
          id={"repository-menu-" <> target}
          role="menuitem"
          class="flex items-center gap-2 rounded-sm px-2 py-1.5 hover:bg-accent focus:bg-accent focus:outline-hidden"
        >
          <.lucide name={icon} /> {text}
        </a>
      </div>
    </Layouts.app>
    """
  end
end
