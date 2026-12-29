defmodule KobaWeb.StallsComponent do
  @moduledoc """
  What does not go on now on the page Home: each stall with its cause, its next actor, and its deadline.
  The owner keeps or discards a stale draft of a ticket here. See `Koba.Work.Stalls`.
  """
  use KobaWeb, :live_component

  alias Koba.Work.{Metrics, Stalls}

  @shown 12

  # The page gives new values when the work or the reads change, so the list is new then.
  @impl true
  def update(assigns, socket),
    do: {:ok, socket |> assign_new(:note, fn -> nil end) |> assign(assigns) |> load()}

  defp load(%{assigns: assigns} = socket) do
    stalls = Stalls.list(drafts: assigns[:drafts] || [], repository: assigns[:repository])

    assign(socket,
      stalls: stalls,
      shown: Enum.take(stalls, @shown),
      now: DateTime.utc_now(:second)
    )
  end

  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{allowed?: false} = work}} = socket) do
    text = KobaWeb.WorkHook.refusal(work, "Koba does not know you, so it changes nothing")
    {:noreply, assign(socket, note: text)}
  end

  def handle_event("keep", %{"item" => item}, socket),
    do:
      act(
        socket,
        item,
        &Stalls.keep_draft/1,
        "The draft stays. Koba shows it again after some days"
      )

  def handle_event("discard", %{"item" => item}, socket),
    do: act(socket, item, &Stalls.discard_draft/1, "The draft is discarded")

  defp act(socket, item, change, text) do
    with {:ok, id} <- Ecto.Type.cast(:id, item),
         {:ok, _item} <- change.(id) do
      # A flash of a component does not come to the page, so the words are here.
      {:noreply, socket |> load() |> assign(note: text)}
    else
      {:error, text} -> {:noreply, assign(socket, note: text)}
      _ -> {:noreply, socket}
    end
  end

  defp place(%{item: item, repository: repository}) when item != nil,
    do: ~p"/plan?#{[repo: repository]}"

  defp place(%{kind: "node"}), do: ~p"/computers"
  defp place(%{url: "" <> url}), do: url

  defp place(%{repository: repository, number: number}) when number != nil do
    case String.split(repository, "/") do
      [owner, name] -> ~p"/tickets/#{owner}/#{name}/#{number}"
      _ -> ~p"/tickets"
    end
  end

  defp place(_stall), do: ~p"/"

  defp name(%{kind: "node", title: title}), do: title
  defp name(%{number: nil, repository: repository}), do: repository

  defp name(%{repository: repository, number: number}),
    do: "#{repository} #{number(digits(number))}"

  defp digits(number), do: if(number =~ ~r/\A\d+\z/, do: String.to_integer(number), else: number)

  defp since(%{since: nil}, _now), do: "time not known"
  defp since(%{since: since}, now), do: "for #{Metrics.time(max(DateTime.diff(now, since), 0))}"

  defp deadline(%{deadline: nil}), do: "No deadline"
  defp deadline(%{late: true, deadline: at}), do: "Late since #{local_time(at)}"
  defp deadline(%{deadline: at}), do: "Until #{local_time(at)}"

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class={[@stalls == [] && !@note && "hidden"]}>
      <p :if={@note} id="stall-note" role="status" class="rounded-lg border p-3 text-sm">
        {@note}.
      </p>
      <section
        :if={@stalls != []}
        aria-label="Stalls"
        class="min-w-0 space-y-3 rounded-xl border bg-card p-4 shadow-xs"
      >
        <div>
          <h2 class="flex items-center gap-2 text-sm font-semibold">
            What does not go on
            <.badge variant="secondary">{length(@stalls)}</.badge>
          </h2>
          <p class="text-xs text-muted-foreground">
            Each one has its cause, who acts next, and a deadline. A stall of one ticket does not stop
            the others.
          </p>
        </div>
        <ul id="stall-list" class="divide-y">
          <li
            :for={stall <- @shown}
            id={"stall-" <> Base.url_encode64(stall.key, padding: false)}
            data-stall={stall.kind}
            data-late={to_string(stall.late)}
            class="space-y-1 py-3 text-sm first:pt-0 last:pb-0"
          >
            <p class="flex flex-wrap items-center gap-x-2 gap-y-1 text-xs text-muted-foreground">
              <.badge variant="outline">{Stalls.kind_text(stall.kind)}</.badge>
              <span>{since(stall, @now)}</span>
              <span class={stall.late && "font-medium text-rose-700 dark:text-rose-300"}>
                {deadline(stall)}
              </span>
            </p>
            <.link
              href={place(stall)}
              class="block font-medium break-words underline-offset-4 hover:underline"
            >
              {name(stall)}{if stall.title != "" and stall.kind != "node", do: " · #{stall.title}"}
            </.link>
            <p class="break-words">{stall.cause}</p>
            <p class="break-words text-xs text-muted-foreground">
              <span class="font-medium text-foreground">Next: {stall.actor}.</span> {stall.next}
            </p>
            <div :if={stall.item && @work.allowed?} class="flex flex-wrap gap-2 pt-1">
              <.link
                navigate={~p"/plan?#{[repo: stall.repository]}"}
                class={button_variant(%{variant: "outline", size: "sm"})}
              >
                Continue on Plan
              </.link>
              <.button
                id={"stall-keep-#{stall.item}"}
                type="button"
                variant="ghost"
                size="sm"
                phx-click="keep"
                phx-value-item={stall.item}
                phx-target={@myself}
              >
                Keep for later
              </.button>
              <.button
                id={"stall-discard-#{stall.item}"}
                type="button"
                variant="ghost"
                size="sm"
                phx-click="discard"
                phx-value-item={stall.item}
                phx-target={@myself}
                data-confirm="Discard this draft? A ticket in a tracker stays."
              >
                Discard
              </.button>
            </div>
          </li>
        </ul>
        <p :if={length(@stalls) > length(@shown)} class="text-xs text-muted-foreground">
          {length(@stalls) - length(@shown)} more. The API has all of them in the part stalls of the
          page home.
        </p>
      </section>
    </div>
    """
  end
end
