defmodule KobaWeb.ComputerStepsComponents do
  @moduledoc """
  The steps of tickets that work on another computer: the form that starts one, and the list with the
  state, the last lines, and the result. See `Koba.Computers.Steps`.
  """
  use KobaWeb, :html

  alias Koba.Computers.Steps

  attr :computer, :map, required: true
  attr :steps, :list, required: true
  attr :connected?, :boolean, required: true
  attr :allowed?, :boolean, required: true

  def steps_card(assigns) do
    clones = (assigns.computer.state && assigns.computer.state.clones) || []

    assigns =
      assign(assigns, clones: Enum.filter(clones, & &1["repository"]), names: Steps.names())

    ~H"""
    <.card id="computer-steps">
      <.card_header>
        <.card_title class="text-lg">Steps on this computer</.card_title>
        <.card_description>
          Koba asks this computer for one step of a ticket. The computer finds the program in the default
          branch of its own clone: a task of mise in <code>.koba/steps.json</code>
          or in <code>.koba/steps/</code>. With a text and without a program, a session of Claude Code
          does the step. The file <code>~/.koba/connector.json</code>
          of the computer can forbid a push, a merge, a release, and a deploy. The code and the
          transcript stay on the computer. One ticket runs on one computer.
        </.card_description>
      </.card_header>
      <.card_content class="space-y-6 text-sm">
        <form
          :if={@allowed? and @clones != []}
          id="computer-step-form"
          phx-submit="step-start"
          class="grid gap-3 sm:grid-cols-2"
        >
          <label class="space-y-1">
            <span class="font-medium">Clone</span>
            <select
              id="computer-step-folder"
              name="folder"
              class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
            >
              <option :for={clone <- @clones} value={clone["folder"]}>
                {clone["folder"]} ({clone["repository"]})
              </option>
            </select>
          </label>
          <label class="space-y-1">
            <span class="font-medium">Ticket</span>
            <input
              id="computer-step-ticket"
              name="ticket"
              required
              maxlength="40"
              placeholder="7 or APP-7"
              class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
            />
          </label>
          <label class="space-y-1">
            <span class="font-medium">Step</span>
            <input
              id="computer-step-name"
              name="step"
              required
              list="computer-step-names"
              value="checks"
              class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
            />
            <datalist id="computer-step-names">
              <option :for={name <- @names} value={name} />
            </datalist>
          </label>
          <label class="space-y-1">
            <span class="font-medium">Branch</span>
            <input
              id="computer-step-branch"
              name="branch"
              maxlength="200"
              placeholder="Empty: feat/ and the ticket"
              class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
            />
          </label>
          <label class="space-y-1 sm:col-span-2">
            <span class="font-medium">Text for a session of Claude Code</span>
            <textarea
              id="computer-step-text"
              name="text"
              rows="3"
              maxlength="12000"
              placeholder="Empty for a step that a program does"
              class="w-full rounded-md border border-input bg-background px-3 py-2 text-sm"
            ></textarea>
          </label>
          <div class="sm:col-span-2">
            <.button type="submit" size="sm">Start the step</.button>
            <span :if={!@connected?} class="ml-2 text-muted-foreground">
              The computer is not connected, so the step waits for it.
            </span>
          </div>
        </form>
        <p :if={@clones == []} class="text-muted-foreground">
          Koba knows no clone with a repository on this computer, so no step can start here.
        </p>

        <p :if={@steps == []} id="computer-steps-none" class="text-muted-foreground">
          No step worked on this computer.
        </p>
        <ul :if={@steps != []} id="computer-steps-list" class="divide-y">
          <li
            :for={step <- @steps}
            id={"computer-step-#{step.id}"}
            data-state={step.state}
            class="space-y-2 py-3 first:pt-0"
          >
            <p>
              <.link
                navigate={step_ticket_path(step)}
                class="font-medium underline-offset-4 hover:underline"
              >
                {step.repository} {step.ticket}
              </.link>
              <span class="ml-1">step <code>{step.step}</code></span>
              <span class="ml-1 text-xs text-muted-foreground">
                branch {step.branch}, started {local_time(step.started_at)}
              </span>
            </p>
            <p data-step-state class={state_class(step.state)}>
              {Steps.state_text(step, @connected?)}
              <span :if={step.reason}>{Steps.reason_text(step.reason)}</span>
              <span :if={step.status}>Status {step.status}.</span>
              <span :if={step.action}>It did this action: {step.action}.</span>
              <span :if={step.commit}>
                Commit <code>{String.slice(step.commit, 0, 10)}</code>.
              </span>
            </p>
            <pre
              :if={(step.summary || step.lines) not in [nil, ""]}
              class="max-h-48 overflow-auto rounded-md bg-muted p-3 text-xs whitespace-pre-wrap break-words"
            >{step.summary || step.lines}</pre>
            <div :if={@allowed? and step.finished_at == nil} class="flex flex-wrap items-end gap-2">
              <.button
                type="button"
                size="sm"
                variant="outline"
                phx-click="step-follow"
                phx-value-step={step.id}
              >
                Read it now
              </.button>
              <.button
                type="button"
                size="sm"
                variant="outline"
                phx-click="step-stop"
                phx-value-step={step.id}
                data-confirm="Stop this step on the computer?"
              >
                Stop
              </.button>
              <form
                :if={step.text}
                id={"computer-step-text-#{step.id}"}
                phx-submit="step-text"
                class="flex flex-1 gap-2"
              >
                <input type="hidden" name="step" value={step.id} />
                <input
                  name="text"
                  required
                  maxlength="4000"
                  aria-label="A text for the session"
                  placeholder="A text for the session"
                  class="h-9 min-w-40 flex-1 rounded-md border border-input bg-background px-3 text-sm"
                />
                <.button type="submit" size="sm" variant="outline">Send</.button>
              </form>
            </div>
          </li>
        </ul>
      </.card_content>
    </.card>
    """
  end

  attr :repository, :string, required: true
  attr :number, :string, required: true

  @doc "The steps of one ticket on other computers, for the page of the ticket. Nothing without one."
  def ticket_steps(assigns) do
    steps = Steps.of_ticket(assigns.repository, assigns.number, 5)
    # A ticket without a step on another computer does not ask which computers are connected.
    connected = if steps == [], do: [], else: Koba.Computers.Connections.list()
    assigns = assign(assigns, steps: steps, connected: connected)

    ~H"""
    <.card :if={@steps != []} id="ticket-computer-steps">
      <.card_header>
        <.card_title class="text-lg">On another computer</.card_title>
      </.card_header>
      <.card_content>
        <ul class="space-y-2 text-sm">
          <li :for={step <- @steps} id={"ticket-computer-step-#{step.id}"} data-state={step.state}>
            <.link
              navigate={~p"/computers/#{step.computer_id}"}
              class="font-medium underline-offset-4 hover:underline"
            >
              {step.computer_name}
            </.link>
            <span class="ml-1">step <code>{step.step}</code>, {local_time(step.started_at)}.</span>
            <span class={state_class(step.state)}>
              {Steps.state_text(step, step.computer_id in @connected)}
            </span>
          </li>
        </ul>
      </.card_content>
    </.card>
    """
  end

  defp step_ticket_path(step) do
    case String.split(step.repository, "/") do
      [owner, name] -> ~p"/tickets/#{owner}/#{name}/#{step.ticket}"
      _ -> ~p"/tickets"
    end
  end

  defp state_class(state) when state in ~w(failed refused lost), do: "text-destructive"
  defp state_class("done"), do: "text-emerald-700 dark:text-emerald-400"
  defp state_class(_state), do: "text-muted-foreground"
end
