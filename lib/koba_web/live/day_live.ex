defmodule KobaWeb.DayLive do
  @moduledoc "The page of the day: what shipped, the demos, what was not proven, and at most three decisions. See issue 82."
  use KobaWeb, :live_view

  alias Koba.Day

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Koba.Planner.subscribe()
    {:ok, socket |> assign(page_title: "Day", comments: %{}) |> load()}
  end

  defp load(socket) do
    report = Day.report()
    assign(socket, report: report, message: Day.message(report), destination: Day.destination())
  end

  # `KobaWeb.WorkHook` handles `:work_changed` for the dialog. The page reads again with each event that is left.
  @impl true
  def handle_info(_event, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{allowed?: false} = work}} = socket) do
    text = KobaWeb.WorkHook.refusal(work, "This page only reads here.")
    {:noreply, put_flash(socket, :error, text)}
  end

  def handle_event(
        "ticket",
        %{"comment" => %{"repository" => repository, "number" => number} = fields},
        socket
      ) do
    case Day.ticket(repository, number, fields["text"]) do
      {:ok, item} ->
        {:noreply,
         socket
         |> assign(comments: Map.delete(socket.assigns.comments, {repository, number}))
         |> put_flash(
           :info,
           "The new ticket is #{item.number || "there"}. The finished ticket stays finished."
         )
         |> load()}

      {:error, message} ->
        {:noreply,
         socket
         |> assign(
           comments: Map.put(socket.assigns.comments, {repository, number}, fields["text"])
         )
         |> put_flash(:error, message)
         |> load()}
    end
  end

  def handle_event("confirm", %{"message" => %{"thread" => thread}}, socket) do
    case Day.confirm(thread) do
      :ok ->
        {:noreply, socket |> put_flash(:info, "Koba sends the message each day now.") |> load()}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("stop", _params, socket) do
    Day.stop()
    {:noreply, socket |> put_flash(:info, "Koba sends no message now.") |> load()}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp run_name(run),
    do: "#{run.repository} #{number(Koba.Api.Answer.number(to_string(run.number)))}"

  defp place_name(destination) do
    case Enum.find(destination.places, &(elem(&1, 1) == destination.thread)) do
      {name, _id} -> name
      nil -> "none"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Day</h1>
        <p class="text-sm text-muted-foreground">
          The last 24 hours, at {local_time(@report.at)}: what shipped, what was not proven, and the
          decisions that wait for you.
        </p>
      </div>

      <.card id="day-decisions">
        <.card_header>
          <.card_title class="text-lg">Decisions</.card_title>
          <.card_description>At most three, the most important first.</.card_description>
        </.card_header>
        <.card_content class="space-y-3 text-sm">
          <p :if={@report.decisions == []} class="text-muted-foreground">No decision waits.</p>
          <article
            :for={decision <- @report.decisions}
            class="decision rounded-lg border p-4"
            data-decision
          >
            <p class="text-xs text-muted-foreground">{run_name(decision.run)} {decision.run.title}</p>
            <p class="mt-1 font-medium break-words">{decision.text}</p>
            <p :if={decision.recommended} class="mt-1 break-words" data-recommended>
              <span class="font-medium text-emerald-700 dark:text-emerald-400">Recommended:</span>
              {decision.recommended}<span :if={decision.why} class="text-muted-foreground">. {decision.why}</span>
            </p>
            <p :if={!decision.recommended} class="mt-1 text-muted-foreground">
              The agent gave no recommendation.
            </p>
            <.link
              navigate={ticket_path(decision.run)}
              class="mt-2 inline-flex min-h-9 items-center font-medium underline underline-offset-4"
            >
              Answer on the ticket
            </.link>
          </article>
          <p :if={@report.more > 0} id="day-more" class="font-medium" role="status">
            {@report.more} more {if @report.more == 1, do: "waits", else: "wait"}.
            <.link navigate={~p"/"} class="underline underline-offset-4">See all</.link>
          </p>
        </.card_content>
      </.card>

      <.card id="day-shipped">
        <.card_header>
          <.card_title class="text-lg">Shipped</.card_title>
          <.card_description>
            {plural(length(@report.shipped), "ticket")} came to the last step.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4 text-sm">
          <p :if={@report.shipped == []} class="text-muted-foreground">
            Nothing shipped in the last 24 hours.
          </p>
          <article
            :for={run <- @report.shipped}
            id={"shipped-#{run.id}"}
            class="space-y-2 border-b pb-4 last:border-0"
          >
            <p>
              <.link
                navigate={ticket_path(run)}
                class="font-medium break-words underline underline-offset-4"
              >{run_name(run)} {run.title}</.link>
              <span class="text-xs text-muted-foreground">{local_time(run.at)}</span>
            </p>
            <p :if={run.summary} class="break-words text-muted-foreground">{run.summary}</p>
            <ul :if={run.made != []} class="space-y-1" data-made>
              <li :for={made <- run.made} class="break-words">
                <span class="text-muted-foreground">New ticket from your comment:</span>
                <a
                  :if={made.item && made.item.url}
                  href={made.item.url}
                  rel="noreferrer"
                  class="font-medium underline underline-offset-4"
                >{made.item.number} {made.item.title}</a>
                <span :if={!(made.item && made.item.url)}>
                  {String.slice(made.comment, 0, 80)}: {(made.item && made.item.error) ||
                    "the draft is in the planner"}.
                  <.link navigate={plan_path([run.repository])} class="underline underline-offset-4">Open the planner</.link>
                </span>
              </li>
            </ul>
            <details :if={@work.allowed?}>
              <summary class="inline-flex min-h-9 cursor-pointer items-center font-medium">
                Write a comment
              </summary>
              <.form
                for={
                  to_form(
                    %{
                      "repository" => run.repository,
                      "number" => to_string(run.number),
                      "text" => @comments[{run.repository, to_string(run.number)}] || ""
                    },
                    as: :comment
                  )
                }
                id={"comment-#{run.id}"}
                phx-submit="ticket"
                class="mt-2 space-y-2"
              >
                <input type="hidden" name="comment[repository]" value={run.repository} />
                <input type="hidden" name="comment[number]" value={run.number} />
                <label class="block space-y-1">
                  <span class="font-medium">Comment</span>
                  <textarea
                    id={"comment-text-#{run.id}"}
                    name="comment[text]"
                    rows="3"
                    maxlength="4000"
                    class="w-full rounded-md border border-input bg-background px-3 py-2"
                  >{@comments[{run.repository, to_string(run.number)}]}</textarea>
                </label>
                <.button
                  type="submit"
                  size="sm"
                  variant="outline"
                  phx-disable-with="Koba makes the ticket…"
                >
                  This comment becomes a new ticket
                </.button>
              </.form>
            </details>
          </article>
        </.card_content>
      </.card>

      <.card id="day-demos">
        <.card_header>
          <.card_title class="text-lg">Demos</.card_title>
          <.card_description>
            The screenshots and the recordings of the changes that you can see.
          </.card_description>
        </.card_header>
        <.card_content class="text-sm">
          <p :if={@report.demos == []} class="text-muted-foreground">No shipped change has a demo.</p>
          <ul class="divide-y">
            <li
              :for={demo <- @report.demos}
              class="flex flex-wrap items-baseline gap-x-3 py-2"
              data-demo={demo.kind}
            >
              <span class="text-xs text-muted-foreground">{run_name(demo.run)}</span>
              <a
                :if={demo.media || demo.href}
                href={demo.media || demo.href}
                rel="noreferrer"
                target="_blank"
                class="font-medium break-words underline underline-offset-4"
              >{demo.label}</a>
              <span :if={!(demo.media || demo.href)} class="font-medium break-words">{demo.label}</span>
            </li>
          </ul>
        </.card_content>
      </.card>

      <.card id="day-not-proven">
        <.card_header>
          <.card_title class="text-lg">Not proven</.card_title>
          <.card_description>
            A shipped change with a criterion that has no proof, or with no check.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-3 text-sm">
          <p :if={@report.not_proven == []} class="text-muted-foreground">
            Each shipped change has its proof.
          </p>
          <article :for={run <- @report.not_proven} data-not-proven>
            <.link
              navigate={ticket_path(run)}
              class="font-medium break-words underline underline-offset-4"
            >{run_name(run)} {run.title}</.link>
            <p :if={run.unchecked} class="text-amber-700 dark:text-amber-400">
              This run started without the checks of Koba.
            </p>
            <ul class="list-disc pl-5 text-muted-foreground">
              <li :for={open <- run.open} class="break-words">
                {open["text"]}{if open["reason"], do: ": " <> open["reason"]}
              </li>
            </ul>
          </article>
        </.card_content>
      </.card>

      <.card id="day-message">
        <.card_header>
          <.card_title class="text-lg">The message of the day</.card_title>
          <.card_description>
            {if @destination.on?,
              do:
                "Koba sends this text one time each day after 18:00, to #{place_name(@destination)}.",
              else:
                "A dry run: this is the text, and nothing leaves Koba until you confirm the destination."}
          </.card_description>
        </.card_header>
        <.card_content class="space-y-3 text-sm">
          <pre
            id="day-message-text"
            class="max-h-80 overflow-auto rounded-md bg-muted p-3 text-xs whitespace-pre-wrap"
          >{@message}</pre>
          <p :if={@destination.sent} class="text-muted-foreground">
            Last message: {@destination.sent}.
          </p>
          <p :if={@destination.error} class="text-red-700 dark:text-red-400" role="alert">
            The last try failed: {@destination.error}
          </p>
          <p :if={@destination.problem} class="text-amber-700 dark:text-amber-400">
            {@destination.problem}.
          </p>
          <.form
            :if={@work.allowed? && !@destination.on? && @destination.places != []}
            for={to_form(%{"thread" => @destination.thread || ""}, as: :message)}
            id="day-destination"
            phx-submit="confirm"
            class="flex flex-wrap items-end gap-3"
          >
            <label class="space-y-1">
              <span class="font-medium">Destination in Discord</span>
              <select
                id="day-thread"
                name="message[thread]"
                class="h-10 w-full rounded-md border border-input bg-background px-3"
              >
                <option
                  :for={{name, id} <- @destination.places}
                  value={id}
                  selected={id == @destination.thread}
                >
                  {name}
                </option>
              </select>
            </label>
            <.button type="submit" id="day-confirm" variant="outline">Confirm this destination, and send the message each day</.button>
          </.form>
          <.button
            :if={@work.allowed? && @destination.on?}
            id="day-stop"
            size="sm"
            variant="outline"
            phx-click="stop"
          >
            Stop the message
          </.button>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
