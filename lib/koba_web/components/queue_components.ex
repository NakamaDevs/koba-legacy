defmodule KobaWeb.QueueComponents do
  @moduledoc "The queue of tickets on the page Agents. See `docs/specs/k54-queue-of-tickets.md`."
  use KobaWeb, :html

  alias Koba.Work.Queue

  attr :queue, :map, required: true
  attr :allowed?, :boolean, required: true

  def queue(assigns) do
    ~H"""
    <.card id="queue">
      <.card_header>
        <div class="flex flex-wrap items-start justify-between gap-3">
          <.card_title class="text-lg">Queue</.card_title>
          <div :if={@allowed?} class="flex gap-2">
            <.button
              :if={@queue.state != "on"}
              id="queue-start"
              size="sm"
              phx-click="queue-start"
            >
              <.lucide name="lucide-play" class="mr-2" /> Start the queue
            </.button>
            <.button
              :if={@queue.state != "off"}
              id="queue-pause"
              variant="outline"
              size="sm"
              phx-click="queue-pause"
            >
              <.lucide name="lucide-pause" class="mr-2" /> Pause
            </.button>
          </div>
        </div>
        <.card_description>
          Local capacity · {@queue.capacity.target} now · Tickets of one repository work together until
          step 11. Only one ticket of a repository integrates (steps 12 to 16) at a time.
          <.link navigate={~p"/releases"} class="underline underline-offset-4">Add a release</.link>
        </.card_description>
        <p id="queue-capacity-check" class="text-sm text-muted-foreground">
          {capacity_check(@queue.capacity)}
        </p>
      </.card_header>
      <.card_content class="space-y-4">
        <p id="queue-state" tabindex="-1" data-queue={@queue.state} class="text-sm font-medium">
          {Queue.state_text(@queue)}
        </p>

        <ul :if={@queue.works != []} class="space-y-2 text-sm">
          <li :for={%{line: line, run: run} <- @queue.works} data-queue-works={line.id}>
            <.ticket line={line} />
            <span class="block text-muted-foreground">
              {Queue.work_text(line, run)}
            </span>
          </li>
        </ul>

        <div :for={{due, title} <- groups()} :if={lines(@queue, due) != []} class="space-y-2">
          <h3 class="text-sm font-medium">{title}</h3>
          <ol id={"queue-" <> due} class="divide-y rounded-lg border">
            <li
              :for={{wait, index} <- Enum.with_index(lines(@queue, due))}
              id={"queue-line-#{wait.line.id}"}
              data-queue-waits={wait.line.id}
              class="flex flex-wrap items-center justify-between gap-3 p-3 text-sm"
            >
              <div class="min-w-0 basis-64 grow">
                <.ticket line={wait.line} />
                <span class={[
                  "block",
                  if(wait.line.problem,
                    do: "text-red-700 dark:text-red-400",
                    else: "text-muted-foreground"
                  )
                ]}>
                  {wait.text}
                </span>
              </div>
              <div :if={@allowed?} class="flex flex-wrap items-center gap-0.5 sm:gap-1">
                <.button
                  :if={wait.line.problem}
                  variant="outline"
                  size="sm"
                  phx-click="queue-again"
                  phx-value-line={wait.line.id}
                >
                  Try again
                </.button>
                <.button
                  id={"queue-next-#{wait.line.id}"}
                  variant="outline"
                  size="sm"
                  phx-click="queue-move"
                  phx-value-how="next"
                  phx-value-line={wait.line.id}
                  aria-label={"Put #{full(wait.line)} first"}
                >
                  Next
                </.button>
                <.icon_button
                  line={wait.line}
                  how="up"
                  icon="lucide-arrow-up"
                  label="up"
                  off?={index == 0}
                />
                <.icon_button
                  line={wait.line}
                  how="down"
                  icon="lucide-arrow-down"
                  label="down"
                  off?={index == length(lines(@queue, due)) - 1}
                />
                <form id={"queue-form-#{wait.line.id}"} phx-change="queue-due">
                  <input type="hidden" name="line" value={wait.line.id} />
                  <select
                    id={"queue-due-#{wait.line.id}"}
                    name="due"
                    aria-label={"When #{full(wait.line)} is due"}
                    class="h-8 w-24 rounded-md border border-input bg-background px-1 text-sm"
                  >
                    {Phoenix.HTML.Form.options_for_select(
                      Enum.map(groups(), fn {due, title} -> {title, due} end),
                      wait.line.due
                    )}
                  </select>
                </form>
                <.button
                  variant="ghost"
                  size="icon"
                  class="size-8"
                  phx-click={
                    if wait.line.kind == "release", do: "release-remove", else: "queue-remove"
                  }
                  phx-value-line={wait.line.id}
                  aria-label={"Remove #{full(wait.line)} from the queue"}
                >
                  <.lucide name="lucide-x" />
                </.button>
              </div>
            </li>
          </ol>
        </div>

        <div :if={@queue.ended != []} class="space-y-2">
          <h3 class="text-sm font-medium">Ended today</h3>
          <ul class="space-y-2 text-sm">
            <li :for={line <- @queue.ended} data-queue-ended={line.id}>
              <.ticket line={line} />
              <span class="block text-muted-foreground">{Queue.end_text(line)}</span>
            </li>
          </ul>
        </div>

        <p id="queue-cost-today" class="text-sm text-muted-foreground">
          Today: {@queue[:use] || Queue.use_text()}
          <span :if={@queue.limit}>
            · The limit of one day is ${Queue.money(@queue.limit)} at API prices
          </span>
        </p>
      </.card_content>
    </.card>
    """
  end

  attr :queue, :map, required: true
  attr :allowed?, :boolean, required: true

  def queue_limit(assigns) do
    ~H"""
    <.card id="queue-settings">
      <.card_header>
        <.card_title class="text-lg">Daily queue limit</.card_title>
        <.card_description>
          At the limit, Koba pauses new tickets. The limit counts the price of the API, also when a
          subscription pays. Today: {@queue[:use] || Queue.use_text()}.
        </.card_description>
      </.card_header>
      <.card_content>
        <form id="queue-cost" phx-submit="queue-cost" class="flex flex-wrap items-end gap-4">
          <label class="space-y-1 text-sm">
            <span class="block font-medium">Highest cost of a day, in dollars at API prices</span>
            <.input
              name="cost"
              id="queue-cost-limit"
              inputmode="decimal"
              value={@queue.limit && Queue.money(@queue.limit)}
              placeholder="No limit"
            />
          </label>
          <.button :if={@allowed?} type="submit" size="sm">Save</.button>
        </form>
      </.card_content>
    </.card>
    """
  end

  attr :line, :map, required: true

  # A release has no ticket. The page Releases has its parts and their logs.
  defp ticket(%{line: %{kind: "release"}} = assigns) do
    ~H"""
    <.link
      navigate={~p"/releases"}
      class="font-medium wrap-anywhere underline-offset-4 hover:underline"
    >
      <.lucide name="lucide-tag" class="mr-1 inline size-3.5" />{@line.repository}: Release
    </.link>
    """
  end

  defp ticket(assigns) do
    ~H"""
    <.link
      navigate={"/tickets/#{@line.repository}/#{@line.number}"}
      class="font-medium wrap-anywhere underline-offset-4 hover:underline"
    >
      {full(@line)}: {@line.title}
    </.link>
    """
  end

  attr :line, :map, required: true
  attr :how, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :off?, :boolean, required: true

  # Not `disabled`, because then the button loses the focus of the keyboard.
  defp icon_button(assigns) do
    ~H"""
    <.button
      id={"queue-#{@how}-#{@line.id}"}
      variant="ghost"
      size="icon"
      phx-click="queue-move"
      phx-value-how={@how}
      phx-value-line={@line.id}
      aria-disabled={to_string(@off?)}
      aria-label={"Move #{full(@line)} #{@label}"}
      class={"size-8 #{@off? && "opacity-40"}"}
    >
      <.lucide name={@icon} />
    </.button>
    """
  end

  # The age of the measurement, the next one, and what the steps that started a moment ago still need.
  defp capacity_check(capacity) do
    age =
      case capacity[:age] do
        nil -> "No measurement yet."
        seconds -> "Measured #{seconds} s ago."
      end

    next =
      case capacity[:next_check] do
        nil -> "The next check starts with the next look."
        0 -> "The next check runs now."
        seconds -> "Next check in #{seconds} s."
      end

    reserved =
      case capacity[:reserved] do
        %{memory: memory, disk: disk} when memory > 0 or disk > 0 ->
          " Reserved for new steps: #{memory} MiB of memory and #{disk} MiB of disk space."

        _ ->
          ""
      end

    "#{age} #{next}#{reserved}"
  end

  defp groups, do: [{"today", "Today"}, {"week", "This week"}, {"later", "Later"}]
  defp lines(queue, due), do: Enum.filter(queue.waits, &(&1.line.due == due))

  defp full(%{kind: "release"} = line), do: "the release of #{line.repository}"

  defp full(line),
    do: "#{line.repository} #{if line.number =~ "-", do: line.number, else: "#" <> line.number}"
end
