defmodule KobaWeb.OutboxLive do
  @moduledoc """
  The writes to a tracker and the pushes that wait for their destination: pending, blocked, and delivered. See
  `Koba.Outbox.Queue`.
  """
  use KobaWeb, :live_view

  alias Koba.Outbox.Queue

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Queue.subscribe()
    {:ok, socket |> assign(page_title: "Outbox") |> load()}
  end

  @impl true
  def handle_info(:outbox, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  # A server only reads GitHub and Linear. See decision 24 of `docs/specs/k36-sign-in-to-the-server.md`.
  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{server?: true}}} = socket),
    do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  def handle_event("end", %{"id" => id}, socket),
    do: act(socket, Queue.finish(entry_id(id)), "Koba ended the entry.")

  def handle_event("again", %{"id" => id}, socket) do
    result = Queue.again(entry_id(id))
    Koba.Outbox.Sender.kick()
    act(socket, result, "The entry is in the queue again.")
  end

  def handle_event("send", _params, socket) do
    Koba.Outbox.Sender.kick()
    {:noreply, put_flash(socket, :info, "Koba sends the entries that wait.")}
  end

  defp act(socket, {:ok, _write}, text),
    do: {:noreply, socket |> put_flash(:info, text) |> load()}

  defp act(socket, {:error, text}, _text), do: {:noreply, put_flash(socket, :error, text)}

  defp entry_id(id) do
    case Integer.parse(to_string(id)) do
      {number, ""} -> number
      _ -> 0
    end
  end

  defp load(socket) do
    open = Queue.list(~w(pending claimed blocked conflict))

    assign(socket,
      summary: Queue.summary(),
      open: open,
      done: Queue.list(~w(delivered ended), 50)
    )
  end

  # The names of the parts of the expected state. See `Koba.Outbox.Tracker.observed/2` and `Koba.Outbox.Git`.
  @expected %{
    "issue" => "Issue",
    "status" => "Board status",
    "release" => "Release",
    "assigned" => "Assigned to the account of Koba",
    "state" => "State",
    "revision" => "Commit of the remote"
  }

  # What the destination had at the read of Koba, as a list of names and values. The time is not in it.
  defp expected(%{expected: %{} = expected}) do
    for {name, value} <- Enum.sort(expected), name != "read_at" do
      {@expected[name] || name, word(value)}
    end
  end

  defp expected(_write), do: []

  defp word(nil), do: "nothing"
  defp word(true), do: "yes"
  defp word(false), do: "no"
  defp word(value) when is_binary(value) or is_number(value), do: to_string(value)
  defp word(value), do: Jason.encode!(value)

  defp read_at(%{expected: %{"read_at" => "" <> text}}) do
    case DateTime.from_iso8601(text) do
      {:ok, time, _} -> time
      _ -> nil
    end
  end

  defp read_at(_write), do: nil

  attr :write, :map, required: true
  attr :class, :string, default: nil

  # The request number of a write, and the state of the destination that the send depends on.
  defp write_detail(assigns) do
    assigns = assign(assigns, expected: expected(assigns.write), read_at: read_at(assigns.write))

    ~H"""
    <details id={"outbox-detail-#{@write.id}"} class={["text-xs text-muted-foreground", @class]}>
      <summary class="cursor-pointer py-1 underline-offset-4 hover:underline">Detail</summary>
      <dl class="grid gap-x-4 gap-y-1 pb-1 sm:grid-cols-[auto_1fr]">
        <dt>Request</dt>
        <dd data-revision={@write.revision}>
          {@write.revision}<span :if={@write.revision > 1}>, the owner or Koba asked again</span>
        </dd>
        <dt>Expected state of the destination</dt>
        <dd data-expected class="break-words">
          <span :if={@expected == []}>Koba did not read the destination yet.</span>
          <span :for={{name, value} <- @expected} class="block">{name}: {value}</span>
          <span :if={@read_at} class="block">Read at {local_time(@read_at)}</span>
        </dd>
      </dl>
    </details>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Outbox</h1>
        <p class="text-sm text-muted-foreground">
          What Koba must still write to a tracker or push, while local work goes on. Koba first reads the
          destination, and then it sends. An entry in this list is not a success. Only "Delivered" is.
        </p>
      </div>

      <.card id="outbox-summary">
        <.card_content class="flex flex-wrap items-center gap-x-8 gap-y-2 p-6 text-sm">
          <p><span class="text-2xl font-semibold">{@summary.pending}</span> pending</p>
          <p><span class="text-2xl font-semibold">{@summary.blocked}</span> blocked</p>
          <p><span class="text-2xl font-semibold">{@summary.delivered}</span> delivered</p>
          <p :if={@summary.oldest} id="outbox-oldest">
            The oldest pending write: {Koba.TrackerWrites.text(@summary.oldest)}
            {@summary.oldest.repository} {@summary.oldest.ticket}, since {local_time(
              @summary.oldest.inserted_at
            )}
          </p>
          <p :if={!@summary.oldest} class="text-muted-foreground">Nothing waits.</p>
          <.button
            :if={!@work.server? and @summary.pending > 0}
            id="outbox-send"
            variant="outline"
            size="sm"
            phx-click="send"
          >
            Send now
          </.button>
        </.card_content>
      </.card>

      <.card id="outbox-open">
        <.card_content class="p-6">
          <h2 class="pb-2 text-lg font-semibold">Pending and blocked</h2>
          <.table id="outbox-open-table">
            <.table_header>
              <.table_row>
                <.table_head>Since</.table_head>
                <.table_head>Where</.table_head>
                <.table_head>What</.table_head>
                <.table_head>State</.table_head>
                <.table_head></.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row :for={write <- @open} id={"outbox-#{write.id}"}>
                <.table_cell class="whitespace-nowrap">{local_time(write.inserted_at)}</.table_cell>
                <.table_cell>{write.repository} {write.ticket}</.table_cell>
                <.table_cell>{Koba.TrackerWrites.text(write)}</.table_cell>
                <.table_cell>
                  <span class="font-medium">{Queue.words(write.state)}</span>
                  <span :if={write.attempts > 0} class="text-muted-foreground">
                    , sent {plural(write.attempts, "time")}
                  </span>
                  <span
                    :if={write.reason}
                    data-conflict={write.state == "conflict"}
                    class={[
                      "block break-words",
                      if(write.state == "conflict",
                        do: "text-amber-700 dark:text-amber-400",
                        else: "text-muted-foreground"
                      )
                    ]}
                  >
                    {write.reason}
                  </span>
                  <.write_detail write={write} />
                </.table_cell>
                <.table_cell class="whitespace-nowrap text-right">
                  <.button
                    :if={!@work.server? and write.state in ~w(blocked conflict)}
                    variant="outline"
                    size="sm"
                    phx-click="again"
                    phx-value-id={write.id}
                  >
                    Try again
                  </.button>
                  <.button
                    :if={!@work.server?}
                    variant="outline"
                    size="sm"
                    phx-click="end"
                    phx-value-id={write.id}
                    data-confirm="Koba then sends this entry no more. Look at the destination first."
                  >
                    End
                  </.button>
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
          <p :if={@open == []} class="pt-4 text-sm text-muted-foreground">
            Nothing waits, and nothing is blocked.
          </p>
        </.card_content>
      </.card>

      <.card id="outbox-done">
        <.card_content class="p-6">
          <h2 class="pb-2 text-lg font-semibold">Delivered</h2>
          <ul class="divide-y text-sm">
            <li
              :for={write <- @done}
              class="flex flex-wrap gap-x-2 py-1.5"
              id={"outbox-done-#{write.id}"}
            >
              <span class="whitespace-nowrap text-muted-foreground">
                {local_time(write.delivered_at || write.updated_at)}
              </span>
              <span>{write.repository} {write.ticket}</span>
              <span>{Koba.TrackerWrites.text(write)}</span>
              <span :if={write.state == "ended"} class="text-muted-foreground">
                {Queue.words(write.state)}
              </span>
              <.write_detail write={write} class="w-full" />
            </li>
          </ul>
          <p :if={@done == []} class="text-sm text-muted-foreground">Koba delivered nothing yet.</p>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
