defmodule KobaWeb.DeliveryComponents do
  @moduledoc "A ticket's most recent outcome, local checks, release records and measured times."
  use KobaWeb, :html
  alias Koba.Work.Artifacts

  defp check_name("diff"), do: "Whitespace"
  defp check_name("format"), do: "Elixir format"
  defp check_name("criteria"), do: "Scenario coverage"
  defp check_name("join"), do: "Combined result"
  defp check_name("api"), do: "API"
  defp check_name(value), do: status_text(value)

  attr :result, :map, required: true

  def outcome(assigns) do
    assigns = assign(assigns, assigns.result)

    ~H"""
    <div :if={@last} id="last-outcome" class="min-w-0 text-sm">
      <span
        :if={@recovered}
        class="inline-flex items-center gap-1 text-xs font-semibold text-emerald-700 dark:text-emerald-300"
        id="recovered-attempt"
      >
        <.lucide name="lucide-circle-check" class="size-3.5" /> Passed on retry
      </span>
      <p class="font-medium leading-snug [overflow-wrap:anywhere]">
        {@last.summary || "#{@last.name} · #{words(@last.state)}"}
      </p>
    </div>
    <details
      :if={@workflow}
      id="ticket-checks"
      class="text-sm"
      phx-mounted={JS.ignore_attributes("open")}
    >
      <summary class="flex min-h-10 cursor-pointer items-center justify-between gap-2">
        <span class="flex items-center gap-1.5 font-medium"><.lucide
          name="lucide-git-branch"
          class="size-4"
        />
        {if @workflow.local, do: "Local checks", else: "Sample checks"}</span>
        <span class="inline-flex items-center gap-2">{Enum.count(
          @workflow.steps,
          &(&1["status"] == "passed")
        )} of {length(@workflow.steps)} passed <.lucide name="lucide-chevron-down" class="size-4" /></span>
      </summary>
      <ul class="divide-y text-xs">
        <li
          :for={step <- @workflow.steps}
          data-check={step["id"]}
          data-status={step["status"]}
          class="grid grid-cols-[1fr_auto] items-center gap-2 py-2"
        >
          <div class="min-w-0 [overflow-wrap:anywhere]">
            <span class="font-medium">{check_name(step["id"])}</span>
            <span :if={step["attempt"] > 1}> · Try {step["attempt"]}</span>
            <div class="text-muted-foreground">
              {if step["needs"] == [],
                do: "Independent",
                else: "After " <> Enum.map_join(step["needs"], ", ", &check_name/1)}
            </div>
            <div :if={step["status"] != "passed" && step["reason"]} data-step-reason>
              {step["reason"]}
            </div>
            <div :if={step["wake_at"]} data-wake>Next try {recorded(step["wake_at"])}</div>
          </div>
          <.badge variant="secondary">{status_text(step["status"])}</.badge>
        </li>
      </ul>
    </details>
    <p
      :if={@targets == :invalid}
      id="delivery-incomplete"
      class="text-sm text-amber-800 dark:text-amber-300"
    >
      Delivery unconfirmed
    </p>
    <div
      :if={is_list(@targets) && @targets != []}
      id="delivery-targets"
      class="divide-y border-y text-sm"
    >
      <div
        :if={hd(@targets)["source"] == "synthetic"}
        class="py-2 text-xs font-medium text-muted-foreground"
      >
        Sample destinations
      </div>
      <div :for={row <- @targets} data-target={row["id"]} class="space-y-1 py-2">
        <div data-candidate class="flex flex-wrap items-center justify-between gap-2">
          <div class="min-w-0 [overflow-wrap:anywhere]">
            <span class="font-medium">{status_text(row["id"])}</span>
            <span :if={candidate(row)} class="ml-1 text-muted-foreground">
              Candidate {candidate(row)}
            </span>
          </div>
          <span
            :if={verified?(row)}
            data-verified
            class="inline-flex items-center gap-1.5 text-xs font-medium text-emerald-700 dark:text-emerald-300"
          >
            <.lucide name="lucide-circle-check" class="size-3.5" />
            Verified · {status_text(row["kind"])}
          </span>
          <span
            :if={!verified?(row)}
            class={[
              "inline-flex items-center gap-1.5 text-xs font-medium",
              stopped?(row) && "text-rose-700 dark:text-rose-300"
            ]}
          >
            <.lucide
              name={if stopped?(row), do: "lucide-circle-exclamation-point", else: "lucide-clock"}
              class="size-3.5"
            />
            {status_text(row["status"])}
          </span>
        </div>
        <p :if={stopped?(row) && row["reason"]} data-reason class="text-xs [overflow-wrap:anywhere]">
          {Artifacts.clean(row["reason"])}
        </p>
        <p
          :if={row["earlier_review"]}
          data-review
          class="text-xs text-muted-foreground [overflow-wrap:anywhere]"
        >
          Store {facts([
            row["earlier_review"]["version"],
            status_text(row["earlier_review"]["status"]),
            recorded(row["earlier_review"]["recorded_at"])
          ])}
        </p>
        <p data-working class="text-xs text-muted-foreground [overflow-wrap:anywhere]">
          Last working version {if row["working_version"],
            do:
              facts([
                row["working_version"],
                status_text(row["working_verification"] || "unknown"),
                recorded(row["working_at"]),
                row["working_receipt"] && "Receipt #{row["working_receipt"]}"
              ]),
            else: "Unknown"}
        </p>
      </div>
    </div>
    """
  end

  defp candidate(row), do: row["version"] || row["candidate_version"]
  defp stopped?(row), do: row["status"] in ~w(rollback rejected failed)

  # A report and a synthetic result never have the success style.
  defp verified?(row),
    do: row["verification"] == "verified" and row["source"] != "synthetic" and not stopped?(row)

  defp facts(values), do: values |> Enum.reject(&is_nil/1) |> Enum.join(" · ")

  defp recorded(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, at, _offset} -> read_time(at)
      _ -> nil
    end
  end

  defp recorded(_value), do: nil

  defp status_text("available"), do: "Available · unverified"
  defp status_text("rollback"), do: "Rolled back"
  defp status_text(value), do: value |> Artifacts.clean() |> words() |> String.capitalize()

  attr :sample, :any, required: true
  attr :repository, :string, default: nil

  def timings(assigns) do
    {state, measurements} =
      case assigns.sample do
        {state, data} -> {state, data}
        state -> {state, nil}
      end

    repairs =
      case measurements do
        %{repairs: rows} when is_list(rows) ->
          rows |> Koba.Delivery.scoped(assigns.repository) |> Enum.take(5)

        _ ->
          []
      end

    assigns = assign(assigns, state: state, data: measurements, repairs: repairs)

    ~H"""
    <details
      id="work-timing"
      data-state={@state}
      class="mt-3 border-t text-xs"
      phx-mounted={JS.ignore_attributes("open")}
    >
      <summary class="flex min-h-10 cursor-pointer items-center justify-between gap-2 font-medium">
        <span class="inline-flex items-center gap-1.5"><.lucide name="lucide-activity" class="size-4" />
        Workspace timing</span>
        <span class="inline-flex items-center gap-1 text-muted-foreground">
          <span :if={@state == :stale}>Last sample · </span>
          {if @data, do: plural(@data.sample, "attempt"), else: status_text(to_string(@state))}
          <.lucide name="lucide-chevron-down" class="size-4" />
        </span>
      </summary>
      <dl :if={@data && @data.sample > 0} class="space-y-2 tabular-nums">
        <div
          :for={
            {id, title, stats} <- [
              {"work-duration", "Duration", @data.duration},
              {"work-delay", "Queue", @data.queue}
            ]
          }
          id={id}
          class="flex flex-wrap items-center justify-between gap-1"
        >
          <dt class="text-muted-foreground">{title} · {plural(stats.sample, "sample")}</dt>
          <dd>
            {if stats.sample == 0,
              do: "Unknown",
              else: "Median #{time(stats.p50)} · P95 #{time(stats.p95)}"}
          </dd>
        </div>
        <div class="flex justify-between gap-1">
          <dt>Failures</dt><dd>{@data.failures}</dd>
        </div>
        <div class="flex justify-between gap-1">
          <dt>Retries</dt><dd>{@data.retries}</dd>
        </div>
        <div class="text-muted-foreground">
          <dt>Last sample</dt><dd>{read_time(@data.observed_at)}</dd>
        </div>
      </dl>
      <ul :if={@repairs != []} class="mt-2 divide-y">
        <li :for={r <- @repairs} id={"repair-#{r.id}"}>
          <.link
            navigate={repair_path(r)}
            class="flex min-h-11 flex-wrap items-center justify-between gap-1 py-1 hover:underline"
          >
            <span class="min-w-0 [overflow-wrap:anywhere]">{r.repository} #{r.number} · Step {r.step}</span>
            <span class="tabular-nums">{time(r.baseline_seconds)} → {time(r.observed_seconds)} · {status_text(
              r.status
            )}</span>
          </.link>
          <.link
            :if={is_integer(r[:item_id])}
            navigate={"/plan?" <> URI.encode_query(repos: r.repository) <> "#plan-item-#{r.item_id}"}
            class="inline-flex min-h-10 items-center gap-1 font-medium underline-offset-4 hover:underline"
          >
            View repair <.lucide name="lucide-arrow-right" class="size-4" />
          </.link>
        </li>
      </ul>
      <p :if={!@data} class="text-muted-foreground">No timing sample from DuckDB.</p>
      <p :if={@data && @data.sample == 0} class="text-muted-foreground">No attempts recorded.</p>
    </details>
    """
  end

  defp repair_path(r) do
    parts = String.split(r.repository, "/") ++ [to_string(r.number)]

    "/tickets/" <>
      Enum.map_join(parts, "/", &URI.encode_www_form/1) <>
      "?" <> URI.encode_query(run: r.run, attempt: r.attempt)
  end

  defp time(n) when is_number(n) and n < 1, do: "#{round(n * 1000)} ms"
  defp time(n) when is_number(n) and n < 60, do: "#{round(n)} s"
  defp time(n) when is_number(n), do: "#{div(round(n), 60)} min #{rem(round(n), 60)} s"
  defp time(_), do: "Unknown"
end
