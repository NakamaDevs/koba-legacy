defmodule KobaWeb.SandboxLive do
  @moduledoc """
  The comparisons of solutions: start one, read its report, select a candidate, and see what the clean-up
  kept. See `Koba.Sandbox.Comparisons`.
  """
  use KobaWeb, :live_view

  alias Koba.{Observer, Outside}
  alias Koba.Sandbox.Comparisons

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Comparisons.subscribe()
    names = Observer.names() |> Enum.sort_by(&String.downcase/1)

    {:ok,
     socket
     |> assign(page_title: "Comparisons", names: names, simulated?: Outside.simulated?())
     |> load()}
  end

  @impl true
  def handle_info(:sandbox_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{allowed?: false} = work}} = socket) do
    text = KobaWeb.WorkHook.refusal(work, "Koba does not know you, so it changes nothing")
    {:noreply, put_flash(socket, :error, text)}
  end

  def handle_event("start", params, socket) do
    case Comparisons.start(params) do
      {:ok, _comparison} ->
        {:noreply, socket |> load() |> put_flash(:info, "The comparison works")}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event(action, %{"id" => id} = params, socket)
      when action in ~w(continue stop select clean) do
    result =
      case Comparisons.get(id) do
        nil -> {:error, "Koba does not have this comparison"}
        comparison when action == "continue" -> Comparisons.continue(comparison)
        comparison when action == "stop" -> Comparisons.stop(comparison)
        comparison when action == "select" -> Comparisons.select(comparison, params["candidate"])
        comparison when action == "clean" -> Comparisons.clean(comparison)
      end

    case result do
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
      _ -> {:noreply, load(socket)}
    end
  end

  defp load(socket) do
    comparisons =
      for comparison <- Comparisons.list() do
        case Comparisons.report(comparison) do
          {:ok, plan, report} ->
            %{
              row: comparison,
              plan: plan,
              report: report,
              working?: Comparisons.working?(comparison),
              differences:
                Map.new(plan.candidates, &{&1.id, Comparisons.difference(comparison, &1.id)})
            }

          _ ->
            %{row: comparison, plan: nil, report: nil, working?: false, differences: %{}}
        end
      end

    assign(socket, comparisons: comparisons)
  end

  defp state(%{row: %{state: "running"}, working?: true}), do: "It works"

  defp state(%{row: %{state: "running"}}),
    do: "A restart of Koba stopped it. Use \"Go on\": a trial with a result does not run again."

  defp state(%{row: %{state: "stopped"} = row}), do: row.message || "It is stopped"
  defp state(%{row: %{state: "done"}}), do: "All trials ended"
  defp state(_), do: "Not started"

  defp verdict(%{reason: :matched}),
    do:
      "All trials had the same conditions, and all checks passed. Koba selects no winner: you do."

  defp verdict(%{reason: :failed_checks}),
    do:
      "A check failed, or a trial is missing. Look at the correctness first. The times decide nothing."

  defp verdict(%{reason: :mismatch}),
    do:
      "The trials do not have the same conditions, or some have no result yet. There is no comparison."

  defp time(nil), do: "not known"
  defp time(%{median: median, min: min, max: max}), do: "#{us(median)} (#{us(min)} to #{us(max)})"

  defp us(number) when number >= 1_000_000, do: "#{Float.round(number / 1_000_000, 1)} s"
  defp us(number) when number >= 1_000, do: "#{Float.round(number / 1_000, 1)} ms"
  defp us(number), do: "#{round(number)} us"

  defp size(nil), do: "not known"
  defp size(%{median: median}), do: bytes(median)

  defp count(value, unit \\ "")
  defp count(nil, _unit), do: "not known"
  defp count(%{median: median}, unit), do: "#{round(median)}#{unit}"

  defp bytes(nil), do: "not known"

  defp bytes(number) when number >= 1_073_741_824,
    do: "#{Float.round(number / 1_073_741_824, 1)} GiB"

  defp bytes(number) when number >= 1_048_576, do: "#{Float.round(number / 1_048_576, 1)} MiB"
  defp bytes(number), do: "#{round(number / 1024)} KiB"

  defp trials(report, candidate), do: Enum.filter(report.rows, &(&1.candidate.id == candidate))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Comparisons of solutions</h1>
        <p class="text-sm text-muted-foreground">
          Koba runs the same test plan for the solution of today and for each candidate, each in its own
          folder, with its own port, database name, and identity. It shows the correctness first, and it
          never selects a winner.
        </p>
      </div>

      <.no_work_here :if={@work.server?} />

      <.card :if={!@work.server?} id="sandbox-start">
        <.card_header>
          <.card_title class="text-lg">Start a comparison</.card_title>
          <.card_description>
            The engine <code>worktree</code>
            is a measured run on this computer. It is a process of the host and not a guest, so it gives
            no isolation of a virtual machine. The engine <code>synthetic</code>
            is a demonstration with invented data.
          </.card_description>
        </.card_header>
        <.card_content>
          <form id="sandbox-form" phx-submit="start" class="grid gap-3 text-sm sm:grid-cols-2">
            <label class="space-y-1">
              <span class="font-medium">Repository</span>
              <select
                id="sandbox-repository"
                name="repository"
                class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              >
                <option :for={name <- @names} value={name}>{name}</option>
              </select>
            </label>
            <label class="space-y-1">
              <span class="font-medium">Ticket</span>
              <input
                id="sandbox-ticket"
                name="ticket"
                required
                maxlength="40"
                placeholder="7 or APP-7"
                class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              />
            </label>
            <label class="space-y-1">
              <span class="font-medium">Engine</span>
              <select
                id="sandbox-engine"
                name="engine"
                class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              >
                <option value="worktree">worktree: a measured run on this computer</option>
                <option
                  :for={engine <- Comparisons.engines() -- ~w(worktree synthetic)}
                  value={engine}
                >
                  {engine}: a virtual machine for each trial, with its own kernel
                </option>
                <option value="synthetic" selected={@simulated?}>
                  synthetic: a demonstration, invented data
                </option>
              </select>
            </label>
            <label class="space-y-1">
              <span class="font-medium">Test plan</span>
              <input
                id="sandbox-task"
                name="task"
                value="mise run verify"
                maxlength="100"
                class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              />
            </label>
            <label class="space-y-1">
              <span class="font-medium">Control</span>
              <input
                id="sandbox-control"
                name="control"
                maxlength="200"
                placeholder="Empty: the default branch of the server"
                class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              />
            </label>
            <label class="space-y-1">
              <span class="font-medium">Candidates, one branch or commit in each line</span>
              <textarea
                id="sandbox-candidates"
                name="candidates"
                rows="2"
                class="w-full rounded-md border border-input bg-background px-3 py-2 text-sm"
              ></textarea>
            </label>
            <label class="space-y-1">
              <span class="font-medium">Rounds, from 2 to 10</span>
              <input
                id="sandbox-rounds"
                name="rounds"
                type="number"
                min="2"
                max="10"
                value="2"
                class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              />
            </label>
            <label class="space-y-1">
              <span class="font-medium">Minutes for one trial, at most 60</span>
              <input
                id="sandbox-minutes"
                name="minutes"
                type="number"
                min="1"
                max="60"
                value="20"
                class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              />
            </label>
            <label class="space-y-1">
              <span class="font-medium">Memory limit in MiB</span>
              <input
                id="sandbox-memory"
                name="memory"
                type="number"
                min="64"
                value="8192"
                class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              />
            </label>
            <label class="space-y-1">
              <span class="font-medium">Storage limit in MiB</span>
              <input
                id="sandbox-storage"
                name="storage"
                type="number"
                min="16"
                value="4096"
                class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              />
            </label>
            <div class="sm:col-span-2">
              <.button type="submit" size="sm">Start</.button>
            </div>
          </form>
        </.card_content>
      </.card>

      <p :if={@comparisons == []} id="sandbox-none" class="text-sm text-muted-foreground">
        There is no comparison.
      </p>

      <.card
        :for={item <- @comparisons}
        id={"comparison-#{item.row.id}"}
        data-state={item.row.state}
        data-engine={item.row.engine}
      >
        <.card_header>
          <.card_title class="text-lg">
            {item.row.repository} {item.row.ticket}
            <span
              :if={item.row.engine == "synthetic"}
              data-synthetic
              class="ml-2 rounded-md border border-amber-500/60 px-2 py-0.5 text-xs font-medium text-amber-700 dark:text-amber-400"
            >
              Synthetic data. Not a measured run.
            </span>
          </.card_title>
          <.card_description>
            {state(item)}. Started {local_time(item.row.started_at)}. Engine {item.row.engine}<span :if={
              item.row.task
            }>, test plan <code>{item.row.task}</code></span>.
          </.card_description>
        </.card_header>
        <.card_content :if={item.report} class="space-y-4 text-sm">
          <p data-verdict={item.report.reason} class="font-medium">{verdict(item.report)}</p>
          <p class="text-xs text-muted-foreground">
            Conditions: host {item.plan.conditions.host}, {item.plan.conditions.architecture}, {item.plan.conditions.cpu} processors,
            memory limit {bytes(item.plan.conditions.memory_bytes)}, storage limit {bytes(
              item.plan.conditions.storage_bytes
            )}, {item.plan.conditions.rounds} rounds, network {item.plan.conditions.network}, cache {item.plan.conditions.cache},
            image <code>{String.slice(item.plan.conditions.image, 0, 19)}</code>, {length(
              item.report.rows
            )} of {length(item.plan.trials)} trials have a result.
          </p>

          <%!-- Side by side on a wide screen, and one below the other on a phone. --%>
          <div class="grid gap-4 md:grid-flow-col md:auto-cols-fr">
            <section
              :for={summary <- item.report.summaries}
              id={"comparison-#{item.row.id}-#{summary.candidate.id}"}
              data-candidate={summary.candidate.id}
              class="space-y-2 rounded-lg border p-3"
            >
              <h3 class="font-semibold">
                {summary.candidate.id}
                <span :if={summary.candidate.id == "control"} class="text-xs font-normal">
                  the solution of today
                </span>
                <span
                  :if={item.row.selected == summary.candidate.id}
                  class="ml-1 rounded bg-emerald-600/15 px-1.5 py-0.5 text-xs text-emerald-700 dark:text-emerald-400"
                >
                  selected by you
                </span>
              </h3>
              <p :if={item.row.sources[summary.candidate.id]} class="text-xs text-muted-foreground">
                Revision <code>{String.slice(item.row.sources[summary.candidate.id], 0, 12)}</code>
              </p>
              <p
                data-correct
                class={
                  if summary.passed == summary.trials and summary.trials > 0,
                    do: "text-emerald-700 dark:text-emerald-400",
                    else: "text-destructive"
                }
              >
                Correctness: {summary.passed} of {summary.trials} trials passed
              </p>
              <ul class="space-y-1 text-xs">
                <li :for={row <- trials(item.report, summary.candidate.id)}>
                  Round {row.round}: {row.status}
                  <span :for={check <- row.checks} class="block pl-3">
                    {check.name}: {if check.passed, do: "passed", else: "failed"}
                  </span>
                </li>
              </ul>
              <dl class="grid grid-cols-2 gap-x-2 gap-y-1 text-xs">
                <dt class="text-muted-foreground">Cold setup</dt>
                <dd>{time(summary.measurements.cold_us)}</dd>
                <dt class="text-muted-foreground">First run</dt>
                <dd>{time(summary.measurements.first_us)}</dd>
                <dt class="text-muted-foreground">Warm run</dt>
                <dd>{time(summary.measurements.warm_us)}</dd>
                <dt class="text-muted-foreground">Processor time</dt>
                <dd>{time(summary.measurements.cpu_us)}</dd>
                <dt class="text-muted-foreground">Memory, highest</dt>
                <dd>
                  {size(summary.measurements.peak_bytes || summary.measurements.observed_bytes)}
                </dd>
                <dt class="text-muted-foreground">Disk</dt>
                <dd>{size(summary.measurements.disk_bytes)}</dd>
                <dt class="text-muted-foreground">Memory, idle</dt>
                <dd>{size(summary.measurements.idle_bytes)}</dd>
                <dt class="text-muted-foreground">Sleep</dt>
                <dd>{time(summary.measurements.sleep_us)}</dd>
                <dt class="text-muted-foreground">Wake</dt>
                <dd>{time(summary.measurements.wake_us)}</dd>
                <dt class="text-muted-foreground">Recovered storage</dt>
                <dd>{size(summary.measurements.recovered_bytes)}</dd>
                <dt class="text-muted-foreground">Isolation</dt>
                <dd>
                  {if summary.measurements.isolation,
                    do: "a virtual machine with its own kernel",
                    else: "none: a process of the host"}
                </dd>
                <dt class="text-muted-foreground">Tokens</dt>
                <dd>{count(summary.measurements.tokens)}</dd>
                <dt class="text-muted-foreground">Cost</dt>
                <dd>{count(summary.measurements.cents, " cents")}</dd>
              </dl>
              <pre
                :if={item.differences[summary.candidate.id] not in [nil, ""]}
                class="max-h-40 overflow-auto rounded-md bg-muted p-2 text-xs whitespace-pre-wrap break-words"
              >{item.differences[summary.candidate.id]}</pre>
              <details :for={row <- trials(item.report, summary.candidate.id)} class="text-xs">
                <summary class="cursor-pointer">The last lines of round {row.round}</summary>
                <pre
                  :for={artifact <- row.artifacts}
                  class="mt-1 max-h-40 overflow-auto rounded-md bg-muted p-2 whitespace-pre-wrap break-words"
                >{Map.get(artifact, :output) || inspect(Map.get(artifact, :result))}</pre>
              </details>
              <.button
                :if={@work.allowed? and item.row.state == "done" and item.row.selected == nil}
                type="button"
                size="sm"
                variant="outline"
                phx-click="select"
                phx-value-id={item.row.id}
                phx-value-candidate={summary.candidate.id}
                data-confirm="Select this candidate? Koba keeps its patch and the report, and removes the folders of the trials."
              >
                Select this candidate
              </.button>
            </section>
          </div>

          <div :if={item.row.cleaned_at} id={"comparison-#{item.row.id}-cleaned"} class="space-y-1">
            <p>
              Clean-up at {local_time(item.row.cleaned_at)}. Recovered storage, measured: {bytes(
                item.row.recovered_bytes
              )}. The report{if item.row.selected, do: " and the selected patch"} stay in Koba.
            </p>
            <p
              :for={kept <- item.row.retained}
              data-retained
              class="text-amber-700 dark:text-amber-400"
            >
              Kept: <code class="break-all">{kept["folder"]}</code>. {Comparisons.reason_text(
                kept["reason"]
              )}
            </p>
          </div>
          <details :if={item.row.patch} class="text-xs">
            <summary class="cursor-pointer font-medium">The selected patch</summary>
            <pre class="mt-1 max-h-96 overflow-auto rounded-md bg-muted p-2 whitespace-pre-wrap break-words">{item.row.patch}</pre>
          </details>

          <div :if={@work.allowed?} class="flex flex-wrap gap-2">
            <.button
              :if={item.row.state in ~w(running stopped) and not item.working?}
              type="button"
              size="sm"
              phx-click="continue"
              phx-value-id={item.row.id}
            >
              Go on
            </.button>
            <.button
              :if={item.row.state == "running" and item.working?}
              type="button"
              size="sm"
              variant="outline"
              phx-click="stop"
              phx-value-id={item.row.id}
            >
              Stop after this trial
            </.button>
            <.button
              :if={item.row.engine == "worktree" and not item.working? and item.row.cleaned_at == nil}
              type="button"
              size="sm"
              variant="outline"
              phx-click="clean"
              phx-value-id={item.row.id}
              data-confirm="Remove the folders of the trials? A folder with work that is in no commit stays."
            >
              Remove the folders of the trials
            </.button>
          </div>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
