defmodule KobaWeb.JidoLive do
  @moduledoc """
  Why a save of a ticket failed, and the numbers of Jido. Studio has the agents and their turns, but no reason
  and no numbers. See `docs/specs/k45-see-what-jido-does.md`.
  """
  use KobaWeb, :live_view

  alias Koba.Tickets.Activity
  alias KobaWeb.Refresh

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Activity.subscribe()

    {:ok, socket |> assign(page_title: "Jido", idle: Koba.Jido.idle_minutes()) |> load()}
  end

  # One read of a repository can save hundreds of tickets.
  @impl true
  def handle_info(:jido_changed, socket), do: {:noreply, Refresh.soon(socket, &load/1)}
  def handle_info(:refresh, socket), do: {:noreply, Refresh.due(socket, &load/1)}

  defp load(socket) do
    activity = Activity.read()

    socket
    |> assign(
      turns: activity.turns,
      saves: activity.saves,
      already: activity.already,
      kept: length(activity.failures)
    )
    |> stream(:failures, activity.failures, reset: true)
  end

  # The name of an agent has "/" and "#".
  defp turn_path(failure) do
    agent = URI.encode(failure.agent, &URI.char_unreserved?/1)
    "/studio/agents/#{agent}/turns?" <> URI.encode_query(turn: failure.turn_id)
  end

  defp time(milliseconds), do: "#{:erlang.float_to_binary(milliseconds, decimals: 1)} ms"

  defp idle(60), do: "1 hour"
  defp idle(minutes), do: plural(minutes, "minute")

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :text, :string, required: true
  attr :numbers, :map, required: true
  slot :inner_block

  defp numbers(assigns) do
    ~H"""
    <.card id={@id}>
      <.card_header>
        <.card_title class="text-lg">{@title}</.card_title>
        <.card_description>{@text}</.card_description>
      </.card_header>
      <.card_content>
        <dl class="grid grid-cols-2 gap-4 text-sm">
          <.fact id={"#{@id}-count"} name="Number" value={@numbers.count} />
          <.fact id={"#{@id}-failures"} name="Failures" value={@numbers.failures} />
          <.fact id={"#{@id}-average"} name="Average time" value={time(@numbers.average)} />
          <.fact id={"#{@id}-longest"} name="Longest time" value={time(@numbers.longest)} />
          {render_slot(@inner_block)}
        </dl>
      </.card_content>
    </.card>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :any, required: true

  defp fact(assigns) do
    ~H"""
    <div>
      <dt class="text-muted-foreground">{@name}</dt>
      <dd id={@id} class="text-xl font-semibold tracking-tight">{@value}</dd>
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div class="flex flex-wrap items-start justify-between gap-4">
        <div class="min-w-0">
          <h1 class="text-2xl font-semibold tracking-tight">Jido</h1>
          <p class="text-sm text-muted-foreground">
            Each ticket has a Jido agent, and each turn of an agent saves its ticket. All on this page is from
            the time since the start of Koba.
          </p>
        </div>
        <%!-- The scripts of Studio need a full load of the page. --%>
        <.link id="open-studio" href="/studio" class={button_variant(%{size: "sm"})}>
          Open Jido Studio
        </.link>
      </div>

      <div class="grid gap-4 md:grid-cols-2">
        <.numbers id="turns" title="Turns" text="The work of the agents." numbers={@turns} />
        <.numbers
          id="saves"
          title="Saves"
          text="The writes to the database. One turn can need more than one."
          numbers={@saves}
        >
          <.fact id="already-there" name="Already there" value={@already} />
        </.numbers>
      </div>

      <p id="idle-limit" class="text-sm text-muted-foreground">
        An agent without work stays in memory for {idle(@idle)}. Then it is not in Studio any more, and its
        ticket stays in the database. "Already there" counts the agents that Koba did not need to create.
      </p>

      <.card id="jido-failures">
        <.card_header>
          <.card_title class="text-lg">Failures</.card_title>
          <.card_description>
            The newest 100 saves of a ticket that failed. A restart of Koba empties this list.
          </.card_description>
        </.card_header>
        <.card_content>
          <p :if={@kept == 0} id="no-failures" class="text-sm text-muted-foreground">
            No save failed since the start of Koba.
          </p>
          <ul id="failures" phx-update="stream" class="divide-y">
            <li
              :for={{id, failure} <- @streams.failures}
              id={id}
              data-kind={failure.kind}
              class="space-y-1 py-3 text-sm first:pt-0 last:pb-0"
            >
              <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
                <.link
                  navigate={ticket_path(failure)}
                  class="font-medium break-all underline-offset-4 hover:underline"
                >
                  {failure.agent}
                </.link>
                <time datetime={DateTime.to_iso8601(failure.at)} class="text-muted-foreground">
                  {Calendar.strftime(failure.at, "%Y-%m-%d %H:%M:%S UTC")}
                </time>
              </div>
              <p>{Activity.reason(failure.kind)}</p>
              <div class="flex flex-wrap items-center gap-2">
                <.badge variant="outline">{failure.type}</.badge>
                <.badge :if={failure.code} variant="outline">{failure.code}</.badge>
                <.link
                  :if={failure.turn_id}
                  href={turn_path(failure)}
                  class="underline underline-offset-4"
                >
                  Open the turn in Studio
                </.link>
              </div>
            </li>
          </ul>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
