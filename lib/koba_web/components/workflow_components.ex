defmodule KobaWeb.WorkflowComponents do
  @moduledoc """
  The checks of step 9 of a ticket, each with the reason that it ran, waited, repeated, or did not apply
  (#140). See `Koba.Workflow.Checks`.
  """
  use KobaWeb, :html

  alias Koba.Workflow.Checks

  attr :run, :map, required: true, doc: "the newest run of the ticket"

  def check_graph(assigns) do
    view =
      case Checks.view(assigns.run.repository, assigns.run.number) do
        {:ok, view} -> view
        _ -> nil
      end

    assigns = assign(assigns, view: view)

    ~H"""
    <details
      :if={@view}
      id="check-graph"
      class="text-sm"
      data-mode={@view["mode"]}
      phx-mounted={JS.ignore_attributes("open")}
    >
      <summary class="flex min-h-10 cursor-pointer items-center justify-between gap-2">
        <span class="flex items-center gap-1.5 font-medium">
          <.lucide name="lucide-workflow" class="size-4" /> Checks of step 9
        </span>
        <span class="inline-flex items-center gap-2 text-muted-foreground">
          {summary(@view)} <.lucide name="lucide-chevron-down" class="size-4" />
        </span>
      </summary>
      <p :if={@view["mode"] == "single"} id="check-graph-reason" class="py-2 text-xs">
        Koba ran the checks one after the other, in one program. {@view["reason"]}
      </p>
      <p
        :if={@view["mode"] == "graph"}
        id="check-graph-revision"
        class="py-2 text-xs text-muted-foreground"
      >
        Revision {String.slice(@view["commit"] || "", 0, 10)} · {@view["budget"]} at the same time ·
        Each result is only for this revision.
      </p>
      <ul :if={@view["steps"] != []} class="divide-y text-xs">
        <li
          :for={step <- @view["steps"]}
          id={"check-graph-#{step["id"]}"}
          data-status={step["status"]}
          class="grid grid-cols-[1fr_auto] items-start gap-2 py-2"
        >
          <div class="min-w-0 space-y-0.5 [overflow-wrap:anywhere]">
            <div>
              <span class="font-medium">{step["name"]}</span>
              <span :if={step["attempt"] > 1}> · Attempt {step["attempt"]}</span>
              <span :if={step["seconds"]}> · {step["seconds"]} s</span>
              <span :if={step["exit"]}> · Status {step["exit"]}</span>
            </div>
            <div class="text-muted-foreground">
              {if step["needs"] == [],
                do: "Independent",
                else: "After " <> Enum.join(step["needs"], ", ")}
            </div>
            <div data-why>{step["why"]}</div>
            <div :if={step["status"] not in ~w(passed) && step["reason"]} data-reason>
              {step["reason"]}
            </div>
            <pre
              :if={step["output"] not in [nil, ""]}
              class="max-h-48 overflow-auto rounded-md bg-muted p-2 font-mono whitespace-pre-wrap"
            >{step["output"]}</pre>
            <ul :if={step["attempts"] != []} class="text-muted-foreground" data-earlier>
              <li :for={past <- step["attempts"]}>
                Attempt {past["attempt"]} for {String.slice(past["commit"] || "", 0, 10)}: {past[
                  "outcome"
                ]}. {past["reason"]}
              </li>
            </ul>
          </div>
          <.badge variant={if step["status"] == "failed", do: "destructive", else: "secondary"}>
            {step["status"]}
          </.badge>
        </li>
      </ul>
    </details>
    """
  end

  defp summary(%{"mode" => "single"}), do: "One program"

  defp summary(%{"steps" => steps}) do
    checks = Enum.filter(steps, &(&1["kind"] == "check"))
    "#{Enum.count(checks, &(&1["status"] == "passed"))} of #{length(checks)} passed"
  end
end
