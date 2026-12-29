defmodule KobaWeb.StallComponents do
  @moduledoc """
  How much the owner must act, and the time without service, for the page Queue & runs. See
  `Koba.Work.Metrics` and `Koba.Service`.
  """
  use KobaWeb, :html

  alias Koba.Work.Metrics

  attr :metrics, :map, required: true
  attr :service, :map, required: true

  def numbers(assigns) do
    ~H"""
    <section
      id="delivery-numbers"
      aria-label="Numbers of the delivery"
      class="space-y-4 rounded-xl border bg-card p-6 shadow-xs"
    >
      <div>
        <h2 class="text-lg font-semibold">Interruptions and recovery</h2>
        <p class="text-sm text-muted-foreground">
          The runs with steps of the last {@metrics.days} days, and of the {@metrics.days} days before them.
        </p>
      </div>
      <dl class="grid gap-4 text-sm sm:grid-cols-2 lg:grid-cols-4">
        <div :for={{id, label, value, before} <- rows(@metrics)} id={"number-#{id}"}>
          <dt class="text-xs text-muted-foreground">{label}</dt>
          <dd class="text-2xl font-semibold tracking-tight tabular-nums">{value}</dd>
          <dd class="text-xs text-muted-foreground">Before: {before}</dd>
        </div>
      </dl>
      <dl class="grid gap-4 text-sm sm:grid-cols-3">
        <div :for={{id, label, wait} <- waits(@metrics.oldest)} id={"oldest-#{id}"}>
          <dt class="text-xs text-muted-foreground">{label}</dt>
          <dd class="font-medium">{Metrics.time(wait && wait.seconds)}</dd>
          <dd :if={wait} class="text-xs break-words text-muted-foreground">
            {wait.repository} {wait.number}
          </dd>
        </div>
      </dl>
      <div id="service-times" class="border-t pt-4 text-sm">
        <h3 class="font-medium">Service</h3>
        <p :if={!@service.current} class="text-muted-foreground">
          Koba has no record of its starts yet.
        </p>
        <dl :if={@service.current} class="mt-2 grid gap-4 sm:grid-cols-3">
          <div id="service-start">
            <dt class="text-xs text-muted-foreground">Last start</dt>
            <dd class="font-medium">{local_time(@service.current.started_at)}</dd>
            <dd class="text-xs text-muted-foreground">Koba {@service.current.version}</dd>
          </div>
          <div id="service-down">
            <dt class="text-xs text-muted-foreground">Time without service before it</dt>
            <dd class="font-medium">
              {if @service.current.down_seconds,
                do: Metrics.time(@service.current.down_seconds),
                else: "No earlier record"}
            </dd>
          </div>
          <div id="service-reconcile">
            <dt class="text-xs text-muted-foreground">Reconciliation after the start</dt>
            <dd class="font-medium">
              {if @service.current.reconcile_ms,
                do: "#{@service.current.reconcile_ms} ms",
                else: "Not done yet"}
            </dd>
            <dd :if={@service.current.reconciled_runs} class="text-xs text-muted-foreground">
              {plural(@service.current.reconciled_runs, "run")} went on
            </dd>
          </div>
        </dl>
      </div>
    </section>
    """
  end

  defp rows(%{now: now, before: before}) do
    [
      {"finished", "Finished tickets", now.finished, before.finished},
      {"interruptions", "Interruptions for each finished ticket",
       value(now.interruptions_per_finished), value(before.interruptions_per_finished)},
      {"recoveries", "Recoveries without you",
       "#{now.unattended_recoveries} of #{now.recoveries}",
       "#{before.unattended_recoveries} of #{before.recoveries}"},
      {"runs", "Runs", now.runs, before.runs}
    ]
  end

  defp value(nil), do: "none"
  defp value(number), do: number

  defp waits(oldest) do
    [
      {"question", "Oldest question for you", oldest.question},
      {"step", "Oldest step that waits for a place", oldest.step},
      {"queue", "Oldest ticket in the queue", oldest.queue}
    ]
  end
end
