defmodule KobaWeb.ProjectsLive do
  @moduledoc """
  What each project has, and what is missing, with the form that fills a gap or sets up a new project, and
  with the table of what Koba can know about each project when it runs. See issues 93, 94, and 51.
  """
  use KobaWeb, :live_view

  alias Koba.{Projects, TelemetryMap, Workspace}
  alias Koba.Projects.{Poller, Scan, Setup}

  @answers %{
    yes: {"Yes", "lucide-circle-check", "text-emerald-700 dark:text-emerald-400"},
    no: {"No", "lucide-circle-x", "text-red-700 dark:text-red-400"},
    not_wanted: {"Not wanted", "lucide-circle-minus", "text-muted-foreground"},
    unknown: {"Not known", "lucide-circle-question-mark", "text-amber-700 dark:text-amber-400"}
  }

  @states %{
    "writes" => "Koba works on this now.",
    "done" => "Done.",
    "failed" => "It failed. Nothing is there, so you can try again.",
    "unsure" => "Koba does not know if it is there. Look, and then say what you see."
  }

  @empty %{"name" => "", "purpose" => "", "repository" => "", "team" => "", "items" => %{}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Workspace.subscribe()
      Scan.subscribe()
    end

    {:ok,
     socket
     |> assign(page_title: "Projects", plan: nil, reading?: false)
     |> assign(thread_form: to_form(%{"name" => "", "thread" => ""}, as: :thread))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    missing? = params["missing"] == "1"

    fields =
      case params["project"] do
        "" <> repository -> prefill(repository)
        _ -> @empty
      end

    {:noreply,
     socket
     |> assign(missing?: missing?, form: to_form(fields, as: :setup), plan: nil)
     |> load()}
  end

  defp load(socket) do
    assign(socket,
      report: Projects.report(missing?: socket.assigns.missing?),
      telemetry: TelemetryMap.report(),
      names:
        Enum.map(Workspace.report().repositories, & &1.repository)
        |> Enum.filter(& &1)
        |> Enum.uniq()
    )
  end

  # The form for the gaps of one project: only the items that are missing are on.
  defp prefill(repository) do
    report = Projects.report()
    row = Enum.find(report.rows, &(String.downcase(&1.repository) == String.downcase(repository)))
    answers = if row, do: Map.new(row.cells, &{&1.item["id"], &1.answer}), else: %{}

    items = %{
      "config" => to_string(row == nil),
      "linear" => to_string(answers["linear"] in [:no, nil]),
      "github_issue" => "false",
      "discord" => to_string(answers["discord"] in [:no, nil])
    }

    %{
      @empty
      | "repository" => repository,
        "name" => repository |> String.split("/") |> List.last(),
        "items" => items
    }
  end

  @impl true
  def handle_info(event, socket) when event in [:workspace_observed, :projects_scanned],
    do: {:noreply, socket |> assign(reading?: false) |> load()}

  def handle_info(_event, socket), do: {:noreply, socket}

  @impl true
  def handle_event("preview", %{"setup" => fields}, socket) do
    socket = assign(socket, form: to_form(fields, as: :setup))

    case Setup.plan(fields) do
      {:ok, plan} -> {:noreply, assign(socket, plan: plan)}
      {:error, message} -> {:noreply, socket |> assign(plan: nil) |> put_flash(:error, message)}
    end
  end

  # Each event below writes. Only the owner on this computer can do that.
  def handle_event(_event, _params, %{assigns: %{work: %{allowed?: false} = work}} = socket),
    do:
      {:noreply,
       put_flash(
         socket,
         :error,
         KobaWeb.WorkHook.refusal(work, "This page only reads here.")
       )}

  def handle_event("read", _params, socket) do
    if Poller.read_now(),
      do: {:noreply, assign(socket, reading?: true)},
      else: {:noreply, put_flash(socket, :error, "This Koba reads no files of repositories.")}
  end

  def handle_event("run", %{"kind" => kind} = params, %{assigns: %{plan: %{} = plan}} = socket) do
    step = Enum.find(plan.steps, &(&1.kind == kind and &1.on?))
    connect = if params["connect"] == "true", do: step && step.existing

    cond do
      step == nil -> {:noreply, put_flash(socket, :error, "This item is not in the preview.")}
      step.problem -> {:noreply, put_flash(socket, :error, step.problem)}
      true -> {:noreply, socket |> told(Setup.run(plan.input, kind, connect)) |> again()}
    end
  end

  def handle_event("settle", %{"key" => key} = params, socket) do
    result = if params["there"] == "true", do: %{"by" => "The owner looked: it is there."}

    case Setup.settle(key, result) do
      {:ok, _action} -> {:noreply, again(socket)}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("thread", %{"thread" => fields}, socket) do
    case Setup.connect_thread(fields["name"], fields["thread"]) do
      :ok ->
        {:noreply,
         socket
         |> assign(thread_form: to_form(%{"name" => "", "thread" => ""}, as: :thread))
         |> put_flash(:info, "koba.json has the thread now.")
         |> load()}

      {:error, message} ->
        {:noreply,
         socket |> assign(thread_form: to_form(fields, as: :thread)) |> put_flash(:error, message)}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp told(socket, {:ok, _action}), do: put_flash(socket, :info, "Done.")
  defp told(socket, {_kind, message}), do: put_flash(socket, :error, message)

  # The preview again, with the new state of each action.
  defp again(%{assigns: %{plan: %{input: input}}} = socket) do
    fields = Map.merge(input, %{"items" => Map.new(Setup.kinds() -- input["off"], &{&1, "true"})})

    case Setup.plan(fields) do
      {:ok, plan} -> socket |> assign(plan: plan) |> load()
      _ -> load(socket)
    end
  end

  defp again(socket), do: load(socket)

  attr :cell, :map, required: true

  defp answer(assigns) do
    {text, icon, color} = @answers[assigns.cell.answer]
    assigns = assign(assigns, text: text, icon: icon, color: color)

    ~H"""
    <details>
      <summary class={[
        "flex min-h-9 cursor-pointer items-center gap-1.5 font-medium whitespace-nowrap",
        @color
      ]}>
        <.lucide name={@icon} class="size-4 shrink-0" /> {@text}
      </summary>
      <p class="mt-1 max-w-[16rem] text-xs break-words text-muted-foreground">
        {@cell.detail}<br />Source: {@cell.source}. Checked: {local_time(@cell.at)}.
      </p>
    </details>
    """
  end

  defp state_text(action), do: @states[action.state]

  defp list_path(missing?), do: if(missing?, do: ~p"/projects?missing=1", else: ~p"/projects")

  defp listed([]), do: "none"
  defp listed(list), do: Enum.join(list, ", ")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Projects</h1>
        <p class="text-sm text-muted-foreground">
          What each project of <code>koba.json</code>
          has, and what is missing. "Not known" is not "no":
          open an answer to see its source and the time of the check.
        </p>
      </div>

      <.config_notice error={@report.config_error} />

      <section
        id="project-counts"
        class="flex flex-wrap items-center gap-x-6 gap-y-2 text-sm"
        role="status"
      >
        <span><span class="font-semibold tabular-nums">{@report.missing}</span>
        missing in {plural(@report.with_gaps, "project")} of {@report.projects}</span>
        <nav id="project-filter" aria-label="Filter" class="flex gap-2">
          <.link
            :for={{missing?, text} <- [{false, "All projects"}, {true, "Missing"}]}
            patch={list_path(missing?)}
            aria-current={@missing? == missing? && "page"}
            class={[
              "inline-flex min-h-11 items-center rounded-full border px-4 font-medium transition-colors sm:min-h-9",
              if(@missing? == missing?, do: "bg-foreground text-background", else: "hover:bg-muted")
            ]}
          >
            {text}
          </.link>
        </nav>
        <span class="text-muted-foreground">Files read: {local_time(@report.read_at)}</span>
        <.button
          :if={@work.allowed?}
          id="read-files"
          size="sm"
          variant="outline"
          phx-click="read"
          disabled={@reading?}
        >
          {if @reading?, do: "Koba reads…", else: "Read the files now"}
        </.button>
      </section>

      <.card id="project-setup-list">
        <.card_content class="p-0">
          <div class="overflow-x-auto">
            <table id="projects" class="w-full min-w-[46rem] text-left text-sm">
              <thead>
                <tr class="border-b text-xs text-muted-foreground">
                  <th scope="col" class="sticky left-0 bg-card px-4 py-3 font-medium">Project</th>
                  <th :for={item <- @report.items} scope="col" class="px-3 py-3 font-medium">
                    {item["name"]}
                  </th>
                </tr>
              </thead>
              <tbody class="divide-y">
                <tr
                  :for={row <- @report.rows}
                  id={"project-" <> slug(row.repository)}
                  data-missing={row.missing}
                >
                  <th
                    scope="row"
                    class="sticky left-0 max-w-[11rem] bg-card px-4 py-3 align-top font-medium break-words"
                  >
                    {row.repository}
                    <span class="block text-xs font-normal text-muted-foreground">
                      {if row.missing == 0, do: "Nothing is missing", else: "#{row.missing} missing"}
                    </span>
                    <.link
                      :if={row.missing > 0}
                      patch={~p"/projects?#{[project: row.repository]}"}
                      class="mt-1 inline-flex min-h-9 items-center text-xs font-medium underline underline-offset-4"
                    >
                      Fill the gaps
                    </.link>
                  </th>
                  <td
                    :for={cell <- row.cells}
                    class="px-3 py-3 align-top"
                    data-item={cell.item["id"]}
                    data-answer={cell.answer}
                  >
                    <.answer cell={cell} />
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
          <p :if={@report.rows == []} class="p-6 text-sm text-muted-foreground">
            {if @missing?, do: "No project has a gap.", else: "koba.json has no project yet."}
          </p>
        </.card_content>
      </.card>

      <.no_work_here :if={@work.server?} />

      <.card :if={!@work.server?} id="project-setup">
        <.card_header>
          <.card_title class="text-lg">Set up a project, or fill a gap</.card_title>
          <.card_description>
            Koba shows the exact text and place first. Then you confirm each action. An item that is off
            is recorded as "not wanted".
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <.form
            for={@form}
            id="setup-form"
            phx-submit="preview"
            class="grid gap-4 text-sm sm:grid-cols-2"
          >
            <label class="space-y-1">
              <span class="font-medium">Name</span>
              <.input id="setup-name" field={@form[:name]} maxlength="80" autocomplete="off" />
            </label>
            <label class="space-y-1">
              <span class="font-medium">Repository</span>
              <.input
                id="setup-repository"
                field={@form[:repository]}
                list="setup-repositories"
                placeholder="owner/name"
                autocomplete="off"
              />
              <datalist id="setup-repositories">
                <option :for={name <- @names} value={name}></option>
              </datalist>
            </label>
            <label class="space-y-1 sm:col-span-2">
              <span class="font-medium">Purpose</span>
              <textarea
                id="setup-purpose"
                name={@form[:purpose].name}
                rows="3"
                maxlength="2000"
                class="w-full rounded-md border border-input bg-background px-3 py-2"
              >{@form[:purpose].value}</textarea>
            </label>
            <label class="space-y-1">
              <span class="font-medium">Team in Linear</span>
              <.input
                id="setup-team"
                field={@form[:team]}
                placeholder="The key, such as APP. Empty: the first team of koba.json"
                autocomplete="off"
              />
            </label>
            <fieldset class="space-y-2 sm:col-span-2">
              <legend class="font-medium">Items</legend>
              <label
                :for={
                  {kind, text} <- [
                    {"config", "An entry in koba.json"},
                    {"linear", "A project in Linear"},
                    {"github_issue", "A first issue on GitHub"},
                    {"discord",
                     "A thread in Discord (without the token or the permission of the bot, a person makes it, and Koba writes the ticket)"}
                  ]
                }
                class="flex min-h-9 items-center gap-2"
              >
                <input type="hidden" name={"setup[items][#{kind}]"} value="false" />
                <input
                  type="checkbox"
                  id={"setup-item-" <> kind}
                  name={"setup[items][#{kind}]"}
                  value="true"
                  checked={(@form[:items].value || %{})[kind] in ["true", true]}
                  class="size-4"
                />
                {text}
              </label>
            </fieldset>
            <div class="sm:col-span-2">
              <.button type="submit" id="setup-preview" variant="outline">Show what Koba will do</.button>
            </div>
          </.form>

          <ol :if={@plan} id="setup-steps" class="space-y-3">
            <li
              :for={step <- @plan.steps}
              id={"setup-step-" <> step.kind}
              class="rounded-lg border p-4 text-sm"
              data-state={step.action && step.action.state}
            >
              <p class="font-medium">{step.title}</p>
              <p :if={!step.on?} class="text-muted-foreground">
                Off. {if step.kind in ["linear", "discord"],
                  do: ~s(The entry in koba.json records it as "not wanted".)}
              </p>
              <div :if={step.on?} class="mt-2 space-y-2">
                <p class="text-muted-foreground break-words">Place: {step.place}</p>
                <pre class="max-h-64 overflow-auto rounded-md bg-muted p-3 text-xs whitespace-pre-wrap">{step.text}</pre>
                <p
                  :if={step.kind == "github_issue"}
                  class="font-medium"
                  data-public={to_string(step.public?)}
                >
                  {if step.public?,
                    do: "Everybody can read this issue: the repository is public.",
                    else: "Only persons with access to the repository can read this issue."}
                </p>
                <p :if={step.person?} class="text-muted-foreground">
                  Only a person can make this. Koba writes a draft of a ticket in the planner.
                </p>
                <p :if={step.existing} class="text-amber-700 dark:text-amber-400">
                  {step.existing["name"]} is there already. {cond do
                    step.there? -> "koba.json has it, so Koba makes nothing."
                    step.existing["id"] -> "Connect it, and Koba makes no new one."
                    true -> nil
                  end}
                </p>
                <p :if={step.note} class="text-muted-foreground break-words">{step.note}</p>
                <p :if={step.problem} role="alert" class="text-red-700 dark:text-red-400">
                  {step.problem}
                </p>

                <div :if={step.action} class="space-y-1" role="status">
                  <p class="font-medium">{state_text(step.action)}</p>
                  <p :if={step.action.error} class="text-muted-foreground break-words">
                    {step.action.error}
                  </p>
                  <p :if={step.action.result["url"]}>
                    <a
                      href={step.action.result["url"]}
                      class="underline underline-offset-4"
                      rel="noreferrer"
                    >{step.action.result["url"]}</a>
                  </p>
                  <p :if={step.action.result["path"]}>
                    <.link navigate={step.action.result["path"]} class="underline underline-offset-4">Open the draft in the planner</.link>
                  </p>
                </div>

                <div :if={@work.allowed? && !step.problem} class="flex flex-wrap gap-2">
                  <.button
                    :if={
                      (step.action == nil or step.action.state == "failed") and !step.there? and
                        !(step.existing && step.existing["id"])
                    }
                    id={"setup-run-" <> step.kind}
                    size="sm"
                    phx-click="run"
                    phx-value-kind={step.kind}
                    phx-disable-with="Koba writes…"
                  >
                    {if step.action, do: "Try again: ", else: "Confirm: "}{step.title}
                  </.button>
                  <.button
                    :if={
                      ((step.action == nil or step.action.state == "failed") and !step.there? and
                         step.existing) && step.existing["id"]
                    }
                    id={"setup-connect-" <> step.kind}
                    size="sm"
                    phx-click="run"
                    phx-value-kind={step.kind}
                    phx-value-connect="true"
                    phx-disable-with="Koba writes…"
                  >
                    Confirm: connect {step.existing["name"]}
                  </.button>
                  <.button
                    :for={
                      {there, text} <- [
                        {"true", "I looked: it is there"},
                        {"false", "I looked: it is not there"}
                      ]
                    }
                    :if={step.action && step.action.state == "unsure"}
                    id={"setup-settle-#{step.kind}-#{there}"}
                    size="sm"
                    variant="outline"
                    phx-click="settle"
                    phx-value-key={step.key}
                    phx-value-there={there}
                  >
                    {text}
                  </.button>
                </div>
              </div>
            </li>
          </ol>
          <p :if={@plan && !@work.allowed?} class="text-sm text-muted-foreground">
            {if @work.server?, do: Setup.refusal(), else: "This page only reads here."}
          </p>

          <.form
            :if={@work.allowed?}
            for={@thread_form}
            id="thread-form"
            phx-submit="thread"
            class="grid items-end gap-3 border-t pt-4 text-sm sm:grid-cols-[1fr_1fr_auto]"
          >
            <p class="text-muted-foreground sm:col-span-3">
              After a person made the thread in Discord, write its number here. Koba adds it to
              <code>discord.threads</code>
              in <code>koba.json</code>.
            </p>
            <label class="space-y-1">
              <span class="font-medium">Name of the project</span>
              <.input id="thread-name" field={@thread_form[:name]} autocomplete="off" />
            </label>
            <label class="space-y-1">
              <span class="font-medium">Number of the thread</span>
              <.input
                id="thread-number"
                field={@thread_form[:thread]}
                inputmode="numeric"
                autocomplete="off"
              />
            </label>
            <.button type="submit" id="thread-save" variant="outline">Add the thread</.button>
          </.form>
        </.card_content>
      </.card>

      <.card id="project-telemetry">
        <.card_header>
          <.card_title class="text-lg">What Koba can know when a project runs</.card_title>
          <.card_description>
            For each part of each project: the errors, the logs, the metrics, the traces, a health check,
            and where they go. Koba reads this in the package files. "None" means that Koba found nothing.
          </.card_description>
        </.card_header>
        <.card_content class="p-0">
          <div class="overflow-x-auto">
            <table id="telemetry" class="w-full min-w-[46rem] text-left text-sm">
              <thead>
                <tr class="border-b text-xs text-muted-foreground">
                  <th scope="col" class="px-4 py-3 font-medium">Project and part</th>
                  <th
                    :for={column <- TelemetryMap.columns()}
                    scope="col"
                    class="px-3 py-3 font-medium"
                  >
                    {String.capitalize(column)}
                  </th>
                  <th scope="col" class="px-3 py-3 font-medium">Sources that exist</th>
                </tr>
              </thead>
              <tbody
                :for={project <- @telemetry}
                id={"telemetry-" <> slug(project.repository)}
                class="divide-y border-b"
              >
                <tr :if={project.lines == []}>
                  <th scope="row" class="px-4 py-3 align-top font-medium break-words">
                    {project.repository}
                  </th>
                  <td
                    colspan={length(TelemetryMap.columns()) + 1}
                    class="px-3 py-3 text-amber-700 dark:text-amber-400"
                  >
                    Not known. {project.error}
                  </td>
                </tr>
                <tr :for={line <- project.lines} data-part={line["part"]}>
                  <th scope="row" class="px-4 py-3 align-top font-medium break-words">
                    {project.repository}
                    <span class="block text-xs font-normal text-muted-foreground">{if line["part"] ==
                                                                                        ".",
                                                                                      do: "the root",
                                                                                      else:
                                                                                        line["part"]}</span>
                  </th>
                  <td
                    :for={column <- TelemetryMap.columns()}
                    class={[
                      "px-3 py-3 align-top break-words",
                      line[column] == [] && "text-muted-foreground"
                    ]}
                  >
                    {listed(line[column])}
                  </td>
                  <td class="px-3 py-3 align-top break-words">
                    {listed(
                      (line["sources"] || []) ++
                        Enum.map(project.health_pages, &("Health page " <> &1))
                    )}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
