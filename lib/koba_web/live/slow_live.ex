defmodule KobaWeb.SlowLive do
  @moduledoc """
  What makes the delivery slow, with numbers, and the proof of a correction. A program calculates all of it.
  See `Koba.Delivery.Slow` (#54).
  """
  use KobaWeb, :live_view

  alias Koba.Delivery.Slow
  alias Koba.Planner.Source

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Koba.Work.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Slow delivery", proof: nil, proof_error: nil)
     |> assign(form: to_form(%{"repository" => "", "day" => "", "step" => ""}))
     |> load()}
  end

  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{server?: true}}} = socket),
    do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  # One click makes the draft of a ticket from a finding. A second click opens the same draft.
  def handle_event("draft", %{"key" => key}, socket) do
    with %{} = finding <- Enum.find(socket.assigns.report.findings, &(&1.key == key)),
         :ok <- Slow.safe?(finding.correction),
         {:ok, plan, _new} <- Source.draft(Slow.source(finding)) do
      {:noreply, push_navigate(socket, to: Source.path(plan))}
    else
      nil ->
        {:noreply,
         socket |> put_flash(:error, "This finding is gone. Read the page again.") |> load()}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("proof", %{"repository" => repository, "day" => day} = params, socket) do
    form = to_form(Map.take(params, ~w(repository day step)))

    with {:ok, day} <- Date.from_iso8601(day),
         {:ok, step} <- step_number(params["step"]),
         true <- repository != "" do
      proof = Slow.proof(repository, day, step)

      {:noreply,
       assign(socket,
         form: form,
         proof_error: nil,
         proof: Map.merge(proof, %{repository: repository, day: day, step: step})
       )}
    else
      _ ->
        {:noreply,
         assign(socket,
           form: form,
           proof: nil,
           proof_error: "Select a repository, and write the day of the release as 2026-12-29."
         )}
    end
  end

  defp step_number(text) when text in [nil, ""], do: {:ok, nil}

  defp step_number(text) do
    case Integer.parse(text) do
      {step, ""} when step in 1..20 -> {:ok, step}
      _ -> :error
    end
  end

  @impl true
  def handle_info(:work_changed, socket), do: {:noreply, KobaWeb.Refresh.soon(socket, &load/1)}
  def handle_info(:refresh, socket), do: {:noreply, KobaWeb.Refresh.due(socket, &load/1)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp load(socket) do
    report = Slow.report()
    plans = Source.plans(Enum.map(report.findings, &Slow.source(&1).key))
    assign(socket, report: report, plans: plans)
  end

  defp result_text("faster"), do: "Faster"
  defp result_text("slower"), do: "Slower"
  defp result_text("the same"), do: "The same"
  defp result_text(_), do: "Not enough runs"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Slow delivery</h1>
        <p class="text-sm text-muted-foreground">
          Koba reads the time and the result of each step, each check and each run of the tests of the last {@report.weeks} weeks. A program calculates the numbers. A proposal never removes a check, a test, or an approval.
        </p>
      </div>

      <.no_work_here :if={@work.server?} />

      <.card id="slow-findings">
        <.card_header>
          <.card_title class="text-lg">What costs the most time</.card_title>
          <.card_description>
            At most 5 findings from {@report.runs} runs, the largest gain first.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <p :if={@report.findings == []} id="no-findings" class="text-sm text-muted-foreground">
            No finding. The runs of the last {@report.weeks} weeks have no check that ran two times for one commit, no failure that went away without a change, and no wait for a person.
          </p>
          <div
            :for={finding <- @report.findings}
            id={"finding-" <> finding.kind <> "-" <> String.replace(finding.repository, "/", "-")}
            class="rounded-lg border p-4 transition-colors hover:bg-muted/40"
          >
            <div class="flex flex-wrap items-start justify-between gap-3">
              <div>
                <p class="font-medium">{finding.title}</p>
                <p class="text-sm text-muted-foreground">{finding.repository}</p>
              </div>
              <.badge variant="secondary" data-saves>
                Saves {Slow.duration(finding.saves_a_week)} each week
              </.badge>
            </div>
            <dl class="mt-3 grid gap-2 text-sm">
              <div>
                <dt class="font-medium">Numbers</dt>
                <dd class="text-muted-foreground">{finding.numbers}</dd>
              </div>
              <div>
                <dt class="font-medium">Cause</dt>
                <dd class="text-muted-foreground">{finding.cause}</dd>
              </div>
              <div>
                <dt class="font-medium">Correction</dt>
                <dd class="text-muted-foreground">{finding.correction}</dd>
              </div>
            </dl>
            <div class="mt-3 flex items-center gap-3">
              <.button
                :if={!@work.server?}
                variant="outline"
                size="sm"
                phx-click="draft"
                phx-value-key={finding.key}
              >
                <.lucide name="lucide-notebook-pen" class="mr-1.5 size-3.5" />
                {if @plans[Slow.source(finding).key], do: "Open the draft", else: "Make a ticket"}
              </.button>
            </div>
          </div>
        </.card_content>
      </.card>

      <.card id="slow-projects">
        <.card_header>
          <.card_title class="text-lg">The numbers of each repository</.card_title>
          <.card_description>
            From the start of a run to its end. A value without data says "no data".
          </.card_description>
        </.card_header>
        <.card_content>
          <p :if={@report.projects == []} id="no-projects" class="text-sm text-muted-foreground">
            No run with steps in the last {@report.weeks} weeks.
          </p>
          <.table :if={@report.projects != []} id="projects">
            <.table_header>
              <.table_row>
                <.table_head>Repository</.table_head>
                <.table_head>Runs</.table_head>
                <.table_head>Middle run</.table_head>
                <.table_head>Slowest run</.table_head>
                <.table_head>Slowest step</.table_head>
                <.table_head>Waited for a person</.table_head>
                <.table_head>Repeated checks</.table_head>
                <.table_head>Corrections</.table_head>
                <.table_head>Use of the sessions</.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row :for={project <- @report.projects}>
                <.table_cell class="font-medium">{project.repository}</.table_cell>
                <.table_cell>{project.runs} ({project.finished} ended)</.table_cell>
                <.table_cell>{Slow.duration(project.middle)}</.table_cell>
                <.table_cell>{Slow.duration(project.slowest)}</.table_cell>
                <.table_cell>
                  <span :for={step <- Enum.take(project.steps, 1)}>
                    Step {step.step}: {Slow.duration(step.seconds)} in {step.attempts} attempts
                  </span>
                  <span :if={project.steps == []}>no data</span>
                </.table_cell>
                <.table_cell>{Slow.duration(project.waited)}</.table_cell>
                <.table_cell>
                  {length(project.repeated)} commits, {Slow.duration(
                    project.repeated
                    |> Enum.map(& &1.seconds)
                    |> Enum.sum()
                  )}
                </.table_cell>
                <.table_cell>{Slow.duration(project.corrections)}</.table_cell>
                <.table_cell>{project.use}</.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </.card_content>
      </.card>

      <.card id="slow-tests">
        <.card_header>
          <.card_title class="text-lg">Tests that are not reliable</.card_title>
          <.card_description>
            A test that failed and then passed for the same files. The result files of the tests of a clone give this list.
          </.card_description>
        </.card_header>
        <.card_content>
          <p :if={@report.unreliable == []} id="no-unreliable" class="text-sm text-muted-foreground">
            No test failed and then passed for the same files, or no clone has result files of its tests.
          </p>
          <.table :if={@report.unreliable != []} id="unreliable">
            <.table_header>
              <.table_row>
                <.table_head>Test</.table_head>
                <.table_head>Repository</.table_head>
                <.table_head>Times</.table_head>
                <.table_head>Time of the failed runs</.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row :for={test <- Enum.take(@report.unreliable, 50)}>
                <.table_cell class="font-mono text-xs">{test.test}</.table_cell>
                <.table_cell>{test.repository}</.table_cell>
                <.table_cell>{test.times}</.table_cell>
                <.table_cell>{Slow.duration(test.seconds)}</.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </.card_content>
      </.card>

      <.card id="slow-proof">
        <.card_header>
          <.card_title class="text-lg">Prove a correction</.card_title>
          <.card_description>
            Koba compares the runs before the day of a release with the runs after it. It needs 5 runs or more on each side. A step compares only equal work.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-3">
          <.form for={@form} id="proof-form" phx-submit="proof" class="flex flex-wrap items-end gap-3">
            <label class="space-y-1 text-sm">
              <span class="block font-medium">Repository</span>
              <select
                id="proof-repository"
                name="repository"
                class="h-9 rounded-md border border-input bg-background px-2 text-sm"
              >
                {Phoenix.HTML.Form.options_for_select(
                  [{"Select", ""} | Enum.map(@report.projects, &{&1.repository, &1.repository})],
                  @form[:repository].value
                )}
              </select>
            </label>
            <label class="space-y-1 text-sm">
              <span class="block font-medium">Day of the release</span>
              <.input field={@form[:day]} type="date" />
            </label>
            <label class="space-y-1 text-sm">
              <span class="block font-medium">Step (optional)</span>
              <.input field={@form[:step]} type="number" min="1" max="20" />
            </label>
            <.button type="submit" variant="outline">Compare</.button>
          </.form>
          <p :if={@proof_error} id="proof-error" class="text-sm text-destructive">{@proof_error}</p>
          <div :if={@proof} id="proof-result" class="rounded-lg border p-4 text-sm">
            <p class="font-medium" data-result={@proof.result}>{result_text(@proof.result)}</p>
            <p class="text-muted-foreground">
              Before {@proof.day}: {Slow.duration(@proof.before)} in the middle of {@proof.runs_before} runs. After: {Slow.duration(
                @proof.after
              )} in the middle of {@proof.runs_after} runs.
            </p>
          </div>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
