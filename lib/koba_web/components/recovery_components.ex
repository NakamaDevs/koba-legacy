defmodule KobaWeb.RecoveryComponents do
  @moduledoc """
  The current problem of a run and the way back to its work, on the page of the ticket. See
  `Koba.Work.Problem` and `Koba.Work.Continuation`.
  """
  use KobaWeb, :html

  alias Koba.Work.{Attempts, Continuation, Problem}

  attr :run, :map, required: true

  @doc "One grouped problem with its next action, and how the owner comes back to the work."
  def recovery(assigns) do
    run = assigns.run
    attempts = if run.mode == "steps", do: Attempts.list(run), else: []
    groups = Problem.groups(run, attempts)
    open = attempts |> Enum.reject(& &1.old) |> List.last()

    sign =
      if open && Attempts.open?(open) do
        limits =
          Map.merge(
            %{silent: 900, attempt: 14_400},
            Application.get_env(:koba, :work_limits, %{})
          )

        Problem.early_text(Problem.early(open, limits), open)
      end

    assigns =
      assign(assigns,
        problem: Problem.current(run, attempts),
        closed: Enum.filter(groups, &(&1.state == "closed")),
        others: groups |> Enum.filter(&(&1.state == "open")) |> Enum.drop(1),
        sign: sign,
        checkpoint: if(attempts != [], do: read(run))
      )

    ~H"""
    <section :if={@problem || @sign || @checkpoint} id="recovery" class="space-y-4 border-t pt-4">
      <p :if={@sign} id="early-sign" role="status" class="text-sm text-amber-700 dark:text-amber-400">
        <.lucide name="lucide-clock" class="mr-1 inline size-4" /> {@sign}
      </p>

      <div :if={@problem} id="current-problem" class="space-y-1 text-sm">
        <h3 class="font-medium">Current problem</h3>
        <p>
          <.badge variant="secondary" data-class={@problem.class}>
            {Problem.class_text(@problem.class)}
          </.badge>
          <span class="ml-1">{@problem.check}</span>
          <span :if={@problem.count > 1} class="text-muted-foreground">
            · reported {@problem.count} times
          </span>
        </p>
        <p class="wrap-anywhere">{@problem.latest.message}</p>
        <p class="text-muted-foreground">
          First in attempt {@problem.first.position}, latest in attempt {@problem.latest.position}.
          Revision: {short(@problem.revision)}.
        </p>
        <p class="font-medium">Next: {@problem.next}</p>
      </div>

      <details :if={@closed != [] or @others != []} id="other-problems" class="text-sm">
        <summary class="cursor-pointer">
          Other problems of this run ({length(@closed) + length(@others)})
        </summary>
        <ul class="mt-2 space-y-1">
          <li :for={problem <- @others ++ @closed}>
            {Problem.class_text(problem.class)} · {problem.check} · {problem.count} times ·
            <span class="text-muted-foreground">{problem.state}</span>
          </li>
        </ul>
      </details>

      <div :if={@checkpoint} id="continuation" class="space-y-1 text-sm">
        <h3 class="font-medium">How to come back to this work</h3>
        <p id="continuation-way" data-way={@checkpoint.way.kind}>
          <span class="font-medium">{way(@checkpoint.way.kind)}.</span> {@checkpoint.way.reason}
        </p>
        <p :if={@checkpoint.way.command}>
          <code class="rounded bg-muted px-1 py-0.5">{@checkpoint.way.command}</code>
          <span class="text-muted-foreground">in the worktree {@run.folder}</span>
        </p>
        <p
          :if={@checkpoint.invalid}
          id="checkpoint-invalid"
          class="text-amber-700 dark:text-amber-400"
        >
          This checkpoint is not valid as proof. {@checkpoint.invalid}
        </p>
        <details id="handoff" class="text-muted-foreground">
          <summary class="cursor-pointer">Handoff</summary>
          <dl class="mt-2 grid gap-x-4 gap-y-1 sm:grid-cols-[12rem_1fr]">
            <dt>Last verified result</dt>
            <dd class="wrap-anywhere">{@checkpoint.handoff || "Not recorded"}</dd>
            <dt>Open decision</dt>
            <dd>
              <span :if={@checkpoint.pending == []}>None</span>
              <span :for={pending <- @checkpoint.pending} class="block wrap-anywhere">
                {pending.text}
              </span>
            </dd>
            <dt>Next check</dt>
            <dd>{@checkpoint.next}</dd>
            <dt>Recorded revision</dt>
            <dd>{short(@checkpoint.revision)}</dd>
            <dt>Revision now</dt>
            <dd>{short(@checkpoint.current_revision)}</dd>
            <dt>Workspace</dt>
            <dd class="wrap-anywhere">{@checkpoint.workspace_id || "Not recorded"}</dd>
          </dl>
          <p :if={@checkpoint.follow_up_of} id="follow-up-of" class="mt-2">
            This run continues an earlier run of the ticket. {@checkpoint.follow_up_reason}
          </p>
          <p :if={@checkpoint.follow_ups != []} id="follow-ups" class="mt-2">
            {length(@checkpoint.follow_ups)} later run(s) continue this one.
          </p>
          <ul :if={@checkpoint.links != []} id="conversation-links" class="mt-2 space-y-1">
            <li :for={link <- @checkpoint.links}>
              Step {link.step}: a new conversation took the work of an earlier one. {link.reason}
            </li>
          </ul>
        </details>
      </div>
    </section>
    """
  end

  # A page must not fail because a clone or a file is not there.
  defp read(run) do
    Continuation.of(run)
  rescue
    _ -> nil
  end

  defp way("open"), do: "Open the live work"
  defp way("resume"), do: "Resume the known conversation"
  defp way("handoff"), do: "Start a new conversation with the handoff"

  defp short(nil), do: "not known"
  defp short(revision), do: String.slice(revision, 0, 12)
end
