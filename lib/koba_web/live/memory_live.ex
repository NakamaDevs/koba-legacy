defmodule KobaWeb.MemoryLive do
  @moduledoc """
  What Koba remembers about each repository. The owner reads, corrects, and deletes each fact. See
  `Koba.Memory`.
  """
  use KobaWeb, :live_view

  alias Koba.{Memory, Observer}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Memory.subscribe()
    names = Observer.names() |> Enum.sort_by(&String.downcase/1)
    {:ok, assign(socket, page_title: "Memory", names: names)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    known = Enum.uniq(socket.assigns.names ++ Enum.map(Memory.repositories(), &elem(&1, 0)))
    repository = if params["repo"] in known, do: params["repo"], else: ""
    {:noreply, socket |> assign(repository: repository, known: known) |> load()}
  end

  @impl true
  def handle_info(:memory_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("select", %{"repo" => ""}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/memory")}

  def handle_event("select", %{"repo" => name}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/memory?#{[repo: name]}")}

  def handle_event(_event, _params, %{assigns: %{work: %{allowed?: false} = work}} = socket) do
    text = KobaWeb.WorkHook.refusal(work, "Koba does not know you, so it changes nothing")
    {:noreply, put_flash(socket, :error, text)}
  end

  def handle_event("add", %{"repository" => repository, "text" => text}, socket) do
    if repository in socket.assigns.known,
      do: done(socket, Memory.add_by_owner(repository, text), "The fact is saved"),
      else: {:noreply, put_flash(socket, :error, "Select a repository")}
  end

  def handle_event("correct", %{"fact" => id, "text" => text}, socket),
    do: with_id(socket, id, &Memory.correct(&1, text), "The fact is corrected")

  def handle_event("delete", %{"id" => id}, socket),
    do: with_id(socket, id, &Memory.delete/1, "The fact is deleted. No later step gets it")

  def handle_event("restore", %{"id" => id}, socket),
    do: with_id(socket, id, &Memory.restore/1, "The fact is back")

  defp with_id(socket, id, change, text) do
    case Ecto.Type.cast(:id, id) do
      {:ok, id} -> done(socket, change.(id), text)
      :error -> {:noreply, socket}
    end
  end

  defp done(socket, {:ok, _fact}, text),
    do: {:noreply, socket |> load() |> put_flash(:info, text)}

  defp done(socket, {:error, text}, _text), do: {:noreply, put_flash(socket, :error, text)}

  defp load(%{assigns: %{repository: repository}} = socket) do
    only = if repository == "", do: nil, else: repository
    assign(socket, facts: Memory.list(only), deleted: Memory.deleted(only))
  end

  defp source(%{source: "owner"}), do: "You wrote it"
  defp source(%{source: "api"}), do: "A program corrected it"

  defp source(%{step: step, number: number}) when number not in [nil, ""],
    do: "Step #{step} of ticket #{number}"

  defp source(%{step: step}), do: "Step #{step}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Memory</h1>
        <p class="text-sm text-muted-foreground">
          A step can save short facts about its repository. The next steps of the same repository get the
          facts that fit, and no other repository gets them. Only a step and you can save a fact. The text
          of a ticket or of a comment never comes here by itself.
        </p>
      </div>

      <form id="memory-repository" phx-change="select" class="max-w-md space-y-1 text-sm">
        <label for="memory-select" class="font-medium">Repository</label>
        <select
          id="memory-select"
          name="repo"
          class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
        >
          <option value="">All repositories</option>
          <option :for={name <- @known} value={name} selected={name == @repository}>{name}</option>
        </select>
      </form>

      <.card :if={@work.allowed?} id="memory-add">
        <.card_header>
          <.card_title class="text-lg">Add a fact</.card_title>
          <.card_description>
            One line with at most {Memory.longest()} characters, such as "This check needs the database".
          </.card_description>
        </.card_header>
        <.card_content>
          <form id="memory-add-form" phx-submit="add" class="flex flex-wrap items-end gap-3 text-sm">
            <div class="space-y-1">
              <label for="memory-add-repository" class="font-medium">Repository</label>
              <select
                id="memory-add-repository"
                name="repository"
                required
                class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              >
                <option :for={name <- @known} value={name} selected={name == @repository}>
                  {name}
                </option>
              </select>
            </div>
            <div class="min-w-64 flex-1 space-y-1">
              <label for="memory-add-text" class="font-medium">Fact</label>
              <.input
                id="memory-add-text"
                type="text"
                name="text"
                value=""
                maxlength={Memory.longest()}
                required
              />
            </div>
            <.button type="submit" size="sm">Save</.button>
          </form>
        </.card_content>
      </.card>

      <.card id="memory-facts">
        <.card_header>
          <.card_title class="text-lg">Facts</.card_title>
          <.card_description>
            {length(@facts)} {if length(@facts) == 1, do: "fact", else: "facts"}, the newest first.
          </.card_description>
        </.card_header>
        <.card_content class="divide-y">
          <p :if={@facts == []} class="text-sm text-muted-foreground">
            There is no fact yet. A step saves one when it finds something that helps a later ticket.
          </p>
          <div
            :for={fact <- @facts}
            id={"fact-#{fact.id}"}
            data-fact={fact.repository}
            class="space-y-2 py-3 first:pt-0 last:pb-0"
          >
            <p class="text-xs text-muted-foreground">
              <span class="font-medium text-foreground">{fact.repository}</span>
              · {source(fact)} · {local_time(fact.updated_at)}
              <span :if={fact.parts != []}>· only for {Enum.join(fact.parts, ", ")}</span>
            </p>
            <p :if={!@work.allowed?} class="text-sm break-words">{fact.text}</p>
            <form
              :if={@work.allowed?}
              id={"fact-form-#{fact.id}"}
              phx-submit="correct"
              class="flex flex-wrap items-center gap-2"
            >
              <input type="hidden" name="fact" value={fact.id} />
              <div class="min-w-64 flex-1">
                <.input
                  id={"fact-text-#{fact.id}"}
                  type="text"
                  name="text"
                  value={fact.text}
                  maxlength={Memory.longest()}
                  aria-label={"The text of fact #{fact.id}"}
                  required
                />
              </div>
              <.button type="submit" variant="outline" size="sm">Save</.button>
              <.button
                id={"fact-delete-#{fact.id}"}
                type="button"
                variant="ghost"
                size="sm"
                phx-click="delete"
                phx-value-id={fact.id}
              >
                Delete
              </.button>
            </form>
          </div>
        </.card_content>
      </.card>

      <.card :if={@deleted != []} id="memory-deleted">
        <.card_header>
          <.card_title class="text-lg">Deleted facts</.card_title>
          <.card_description>
            No step gets these facts, and no step can save them again.
          </.card_description>
        </.card_header>
        <.card_content class="divide-y">
          <div
            :for={fact <- @deleted}
            id={"deleted-fact-#{fact.id}"}
            class="flex flex-wrap items-center justify-between gap-2 py-3 first:pt-0 last:pb-0"
          >
            <div class="min-w-0 text-sm">
              <p class="break-words text-muted-foreground line-through">{fact.text}</p>
              <p class="text-xs text-muted-foreground">
                {fact.repository} · {source(fact)} · deleted {local_time(fact.updated_at)}
              </p>
            </div>
            <.button
              :if={@work.allowed?}
              id={"fact-restore-#{fact.id}"}
              type="button"
              variant="ghost"
              size="sm"
              phx-click="restore"
              phx-value-id={fact.id}
            >
              Take it back
            </.button>
          </div>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
