defmodule KobaWeb.RunsReviewLive do
  @moduledoc "What repeats in the runs of the tickets, its cause, and what Koba did. See `Koba.RunsReview`."
  use KobaWeb, :live_view

  alias Koba.{RunsReview, Tasks}
  alias Koba.RunsReview.Usage

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Tasks.subscribe()
    {:ok, socket |> assign(page_title: "Review of the runs") |> load()}
  end

  # This page has no check of a person. On a server, nobody changes a setting.
  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{server?: true}}} = socket),
    do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  def handle_event(
        "settings",
        %{"minutes" => minutes, "limit" => limit, "weekly" => weekly},
        socket
      ) do
    with {minutes, ""} <- Integer.parse(minutes),
         {limit, ""} <- Integer.parse(limit),
         {weekly, ""} <- Integer.parse(weekly),
         :ok <- RunsReview.set_minutes(minutes),
         :ok <- RunsReview.set_limit(limit),
         :ok <- RunsReview.set_weekly(weekly) do
      {:noreply, socket |> put_flash(:info, "Saved") |> load()}
    else
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
      _ -> {:noreply, put_flash(socket, :error, "Write a number")}
    end
  end

  def handle_event("run", _params, socket) do
    case Tasks.find(RunsReview.id()) do
      nil ->
        {:noreply, put_flash(socket, :error, "This Koba does not have this task")}

      task ->
        case Tasks.start(task) do
          {:ok, _} -> {:noreply, load(socket)}
          {:error, text} -> {:noreply, put_flash(socket, :error, text)}
        end
    end
  end

  @impl true
  def handle_info({:task_changed, _}, socket),
    do: {:noreply, KobaWeb.Refresh.soon(socket, &load/1)}

  def handle_info(:refresh, socket), do: {:noreply, KobaWeb.Refresh.due(socket, &load/1)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp load(socket) do
    view = RunsReview.view()

    assign(socket,
      view: view,
      form:
        to_form(%{
          "minutes" => to_string(view.minutes),
          "limit" => to_string(view.limit),
          "weekly" => to_string(view.weekly)
        })
    )
  end

  defp percent(%{"percent" => percent}) when is_number(percent), do: "#{percent} %"
  defp percent(_limit), do: "not known"

  defp minutes(nil), do: "not known"
  defp minutes(seconds), do: Tasks.time_text(seconds)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 class="text-2xl font-semibold tracking-tight">Review of the runs</h1>
          <p class="text-sm text-muted-foreground">
            Koba examines the runs of the tickets that changed, and finds what fails again and again. One
            cause makes one ticket, and the ticket goes to the first place of the queue.
          </p>
          <p id="looked-at" class="mt-1 text-sm text-muted-foreground">
            Last look: {if @view.looked_at, do: local_time(@view.looked_at), else: "not yet"}.
            <.link
              navigate={~p"/tasks/#{RunsReview.id()}"}
              class="font-medium underline-offset-4 hover:underline"
            >
              See the runs of this task
            </.link>
          </p>
        </div>
        <.button :if={!@work.server?} id="run-review" variant="outline" phx-click="run">
          <.lucide name="lucide-play" class="mr-1.5 size-3.5" /> Look now
        </.button>
      </div>

      <.no_work_here :if={@work.server?} />

      <.card id="payment">
        <.card_header>
          <.card_title class="text-lg">What pays, and the limits</.card_title>
          <.card_description>
            {Usage.payment_text(@view.usage)} The numbers come from Claude Code, for the full account. Koba
            cannot know the part of one run.
          </.card_description>
        </.card_header>
        <.card_content>
          <.table :if={(@view.usage["limits"] || []) != []} id="limits">
            <.table_header>
              <.table_row>
                <.table_head>Limit</.table_head>
                <.table_head>Used</.table_head>
                <.table_head>New start</.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row :for={limit <- @view.usage["limits"]}>
                <.table_cell>{limit["name"]}</.table_cell>
                <.table_cell>{percent(limit)}</.table_cell>
                <.table_cell>{limit["resets_at"]}</.table_cell>
              </.table_row>
            </.table_body>
          </.table>
          <p
            :if={(@view.usage["limits"] || []) == []}
            id="no-limits"
            class="text-sm text-muted-foreground"
          >
            The limits are not known. Claude Code gave no report of the use.
          </p>
        </.card_content>
      </.card>

      <.card id="check-line">
        <.card_header>
          <.card_title class="text-lg">The complete check</.card_title>
          <.card_description>
            Only one complete check works at a time on this computer, also when an agent or a person
            starts it outside Koba. The others wait in a line.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-1 text-sm">
          <p :if={!@view.check.works} id="check-free" class="text-muted-foreground">
            No complete check works now.
          </p>
          <p :if={@view.check.works} id="check-works" class="break-words">
            Works now: process {@view.check.works.process} in <code>{@view.check.works.folder}</code>
          </p>
          <ol :if={@view.check.waits != []} id="check-waits" class="list-decimal space-y-1 pl-5">
            <li :for={entry <- @view.check.waits} class="break-words">
              Waits: process {entry.process} in <code>{entry.folder}</code>
            </li>
          </ol>
          <p :if={@view.check.works && @view.check.waits == []} class="text-muted-foreground">
            No check waits in the line.
          </p>
        </.card_content>
      </.card>

      <.card :if={!@work.server?} id="review-settings">
        <.card_header>
          <.card_title class="text-lg">Settings</.card_title>
          <.card_description>
            {@view.made_today} of {@view.limit} new tickets of today are made.
            <span id="weekly-now">
              The weekly limit of the subscription is now at {if @view.weekly_now,
                do: "#{@view.weekly_now} percent",
                else: "a percentage that is not known"}.
            </span>
            Claude Code gives only the percentage of the limits of one week, and no number for one day. So
            the limit for the use of the subscription is a weekly percentage.
          </.card_description>
          <p
            :if={@view.stop}
            id="review-stopped"
            class="text-sm font-medium text-amber-700 dark:text-amber-400"
          >
            {@view.stop}.
          </p>
        </.card_header>
        <.card_content>
          <.form
            for={@form}
            id="review-settings-form"
            phx-submit="settings"
            class="flex flex-wrap items-end gap-4"
          >
            <label class="grid gap-1 text-sm">
              <span>Look each</span>
              <select
                id="review-minutes"
                name="minutes"
                class="h-9 rounded-md border bg-background px-2 text-sm"
              >
                <option
                  :for={{text, value} <- [{"60 minutes", "60"}, {"30 minutes", "30"}]}
                  value={value}
                  selected={@form[:minutes].value == value}
                >
                  {text}
                </option>
              </select>
            </label>
            <label class="grid gap-1 text-sm">
              <span>New tickets for one day, at most</span>
              <.input field={@form[:limit]} type="number" min="0" max="20" class="w-24" />
            </label>
            <label class="grid gap-1 text-sm">
              <span>Stop the review when the weekly limit is above this percentage</span>
              <.input field={@form[:weekly]} type="number" min="1" max="100" class="w-24" />
            </label>
            <.button type="submit" variant="outline">Save</.button>
          </.form>
        </.card_content>
      </.card>

      <.card id="groups">
        <.card_header>
          <.card_title class="text-lg">What repeats</.card_title>
          <.card_description>
            The same failure in more than one attempt, a correction without an effect, a step that
            goes back in most tickets, and a run that does not start for 15 minutes. Each {RunsReview.Simplify.days()} days,
            Koba also looks at one full repository, and proposes at most {RunsReview.Simplify.most()} things that can go away.
          </.card_description>
        </.card_header>
        <.card_content>
          <p :if={@view.groups == []} id="no-groups" class="text-sm text-muted-foreground">
            Koba found nothing that repeats.
          </p>
          <ul :if={@view.groups != []} class="divide-y">
            <li
              :for={%{group: group} = row <- @view.groups}
              id={"group-" <> group.key}
              data-state={group.state}
              class="space-y-1 py-3 text-sm"
            >
              <div class="flex flex-wrap items-center gap-2">
                <.badge variant={if group.state in ["helped"], do: "secondary", else: "outline"}>
                  {RunsReview.state_text(group.state)}
                </.badge>
                <span class="font-medium break-words">{group.title}</span>
              </div>
              <p :if={group.kind == "simplification"} class="text-xs text-muted-foreground">
                {group.repository}. A proposal of the look at the full repository. Found: {local_time(
                  group.last_at
                )}.
              </p>
              <p :if={group.kind == "simplification"} data-proposal class="break-words">
                {List.first(group.data["texts"] || [])} Why the behavior stays the same: {group.proof}
              </p>
              <p :if={group.kind != "simplification"} class="text-xs text-muted-foreground">
                {group.repository}. {group.count} times in {length(group.data["tickets"] || [])} tickets, {minutes(
                  group.data["seconds"]
                )} of work, {RunsReview.use_text(group.data, @view.usage["payment"])}. Last time: {local_time(
                  group.last_at
                )}.
              </p>
              <p :if={group.cause} class="break-words">
                Cause: <span class="font-medium">{group.cause}</span>
                (sure: {group.sure}). {group.proof}
              </p>
              <p :if={group.note} class="break-words text-muted-foreground">{group.note}</p>
              <p :if={row.ticket && row.ticket.number} class="text-xs">
                Ticket
                <a
                  :if={row.ticket.url}
                  href={row.ticket.url}
                  target="_blank"
                  rel="noopener noreferrer"
                  class="underline underline-offset-4"
                >{row.ticket.number}</a>
                <span :if={!row.ticket.url}>{row.ticket.number}</span>
                in {row.ticket.repository}
              </p>
              <.link
                :if={row.plan_path && !(row.ticket && row.ticket.number)}
                navigate={row.plan_path}
                class="text-xs underline underline-offset-4"
              >
                See the draft of the ticket
              </.link>
            </li>
          </ul>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
