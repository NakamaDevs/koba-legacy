defmodule KobaWeb.ComputersLive do
  @moduledoc "This computer and the other ones, and the code that adds one. See `docs/specs/k34-many-computers.md`."
  use KobaWeb, :live_view

  alias Koba.Computers
  alias Koba.Computers.{Connections, Inventory, Recovery}

  @page 25

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Computers.subscribe()
      Process.send_after(self(), :inventory_age, :timer.minutes(1))
    end

    {:ok,
     socket
     |> assign(page_title: "Computers", adding?: false, code: nil, form: form())
     |> assign(target_filter: %{"root" => "", "q" => ""}, target_limit: @page)
     |> stream_configure(:targets, dom_id: &target_id/1)
     |> load()}
  end

  defp form, do: to_form(%{"name" => ""}, as: :computer)

  defp load(socket) do
    computers = Computers.list()
    connected = Connections.list()

    socket
    |> assign(computers: computers, connected: connected)
    |> assign(recovery: Map.new(computers, &{&1.id, Recovery.page(&1, connected)}))
    |> inventory()
  end

  defp target_id(row),
    do: "target-" <> row.computer_id <> "-" <> Base.url_encode64(row.folder, padding: false)

  defp inventory(socket) do
    %{computers: computers, connected: connected, target_filter: filter, target_limit: limit} =
      socket.assigns

    rows = Inventory.rows(computers, connected)
    roots = rows |> Enum.map(& &1.root) |> Enum.uniq() |> Enum.sort()
    filtered = Inventory.filter(rows, filter["root"], filter["q"])

    socket
    |> assign(
      target_form: to_form(filter, as: :target),
      target_roots: roots,
      target_count: length(filtered)
    )
    |> stream(:targets, Enum.take(filtered, limit), reset: true)
  end

  @impl true
  def handle_info(:computers_changed, socket) do
    socket = load(socket)
    code = socket.assigns.code

    # The computer used the code, so nobody needs it now.
    if code && Enum.any?(socket.assigns.computers, &(&1.name == code.name)),
      do:
        {:noreply,
         socket
         |> assign(adding?: false, code: nil)
         |> put_flash(:info, "#{code.name} is added")},
      else: {:noreply, socket}
  end

  def handle_info(:inventory_age, socket) do
    Process.send_after(self(), :inventory_age, :timer.minutes(1))
    # The cause of a recovery depends on the age of the last read, so it is read again too.
    {:noreply, load(socket)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("search", params, socket) do
    filter = params["target"] || %{}
    root = if is_map(filter) and is_binary(filter["root"]), do: filter["root"], else: ""

    q =
      if is_map(filter) and is_binary(filter["q"]),
        do: String.slice(filter["q"], 0, 201),
        else: ""

    {:noreply,
     socket
     |> assign(target_filter: %{"root" => root, "q" => q}, target_limit: @page)
     |> inventory()}
  end

  def handle_event("more", _params, socket) do
    {:noreply, socket |> update(:target_limit, &(&1 + @page)) |> inventory()}
  end

  def handle_event(_event, _params, %{assigns: %{work: %{computers?: false}}} = socket),
    do: {:noreply, put_flash(socket, :error, "Koba does not know you, so it changes nothing")}

  def handle_event("open", _params, socket),
    do: {:noreply, assign(socket, adding?: true, code: nil, form: form())}

  def handle_event("close", _params, socket),
    do: {:noreply, assign(socket, adding?: false, code: nil)}

  def handle_event("add", %{"computer" => %{"name" => "" <> name}}, socket) do
    case Computers.new_code(name, DateTime.utc_now()) do
      {:ok, code} ->
        {:noreply, assign(socket, code: code)}

      {:error, text} ->
        form = to_form(%{"name" => name}, as: :computer, errors: [name: {text, []}])
        {:noreply, assign(socket, form: form)}
    end
  end

  # The clones that Git gave no complete answer about.
  defp unknown(state) do
    Enum.count(state.clones, fn clone ->
      clone["worktrees_outside"] == nil or
        Enum.any?(
          [clone | clone["worktrees"]],
          &(&1["changes"] == nil or &1["last_commit_at"] == nil)
        )
    end)
  end

  defp worktrees(state), do: state.clones |> Enum.map(&length(&1["worktrees"])) |> Enum.sum()

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 class="text-2xl font-semibold tracking-tight">Computers</h1>
          <p class="text-sm text-muted-foreground">
            Koba shows the clones, the worktrees, and the Rex server of each computer. It only reads them.
          </p>
        </div>
        <.button :if={@work.computers?} id="add-computer" size="sm" phx-click="open">
          <.lucide name="lucide-plus" class="mr-2" /> Add a computer
        </.button>
      </div>

      <.no_work_here :if={@work.server?} />

      <div class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <.card id="this-computer">
          <.card_header>
            <.card_title class="text-lg">
              {if @work.server?, do: "This server", else: "This computer"}
            </.card_title>
            <.card_description>Koba runs here.</.card_description>
          </.card_header>
          <.card_content class="flex gap-4 text-sm">
            <.link navigate={~p"/repositories"} class="underline underline-offset-4">Repositories</.link>
            <.link navigate={~p"/agents"} class="underline underline-offset-4">Agents</.link>
          </.card_content>
        </.card>

        <.card :for={computer <- @computers} id={"computer-#{computer.id}"} class="min-w-0">
          <.card_header>
            <.card_title class="text-lg break-words">
              <.link
                navigate={~p"/computers/#{computer.id}"}
                class="underline-offset-4 hover:underline"
              >
                {computer.name}
              </.link>
            </.card_title>
            <.computer_connection connected?={computer.id in @connected} computer={computer} />
          </.card_header>
          <.card_content class="space-y-1 text-sm">
            <p :if={!computer.state} class="text-muted-foreground">Koba has no state of it yet.</p>
            <div :if={computer.state} class="space-y-1">
              <p>
                {plural(length(computer.state.clones), "clone")}, {plural(
                  worktrees(computer.state),
                  "worktree"
                )}
              </p>
              <p :if={unknown(computer.state) > 0} class="text-amber-700 dark:text-amber-400">
                Not all is known about {plural(unknown(computer.state), "clone")}
              </p>
              <.computer_rex state={computer.state} />
            </div>
            <div
              :if={@recovery[computer.id] && @recovery[computer.id].status != :current}
              id={"recovery-#{computer.id}"}
              data-status={@recovery[computer.id].status}
              class="space-y-0.5 border-t pt-2"
            >
              <p class="font-medium text-amber-700 dark:text-amber-400">
                <.lucide
                  name="lucide-triangle-exclamation-point"
                  class="mr-1 size-4 align-text-bottom"
                />{@recovery[
                  computer.id
                ].cause}
              </p>
              <p class="text-muted-foreground">Next check: {@recovery[computer.id].next_step}</p>
            </div>
            <p
              :if={@recovery[computer.id] && @recovery[computer.id].open}
              id={"recovery-open-#{computer.id}"}
              class="text-amber-700 dark:text-amber-400"
            >
              An attempt of recovery has no end.
              <.link navigate={~p"/computers/#{computer.id}"} class="underline underline-offset-4">
                See it
              </.link>
            </p>
            <p
              :if={@recovery[computer.id] && @recovery[computer.id].records != []}
              class="text-muted-foreground"
            >
              {plural(length(@recovery[computer.id].records), "saved attempt")} of recovery
            </p>
          </.card_content>
        </.card>
      </div>

      <.card id="target-inventory">
        <.card_header>
          <.card_title class="text-lg">Find a clone</.card_title>
          <.card_description>
            Compare the folders that each connector reports. A working Rex server does not permit Koba to start work here.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <.form
            for={@target_form}
            id="target-filter"
            phx-change="search"
            phx-submit="search"
            class="grid items-end gap-3 text-sm sm:grid-cols-[1fr_1fr_auto]"
          >
            <label class="min-w-0 space-y-1">
              <span class="font-medium">Repository</span>
              <.input
                id="target-name"
                field={@target_form[:q]}
                placeholder="Owner or name"
                maxlength="201"
                phx-debounce="180"
              />
            </label>
            <label class="min-w-0 space-y-1">
              <span class="font-medium">Root</span>
              <select
                id="target-root"
                name={@target_form[:root].name}
                class="h-10 w-full rounded-md border border-input bg-background px-3"
              >
                <option value="" selected={@target_form[:root].value == ""}>All roots</option>
                <option
                  :for={root <- @target_roots}
                  value={root}
                  selected={root == @target_form[:root].value}
                >
                  {root}
                </option>
                <option
                  :if={
                    @target_form[:root].value != "" and @target_form[:root].value not in @target_roots
                  }
                  value={@target_form[:root].value}
                  selected
                >
                  {@target_form[:root].value} (no longer reported)
                </option>
              </select>
            </label>
            <.button type="button" id="targets-reset" variant="outline" phx-click="search">Clear filters</.button>
          </.form>
          <p id="target-count" class="text-sm text-muted-foreground" role="status">
            {plural(@target_count, "clone")} · Read only
          </p>
          <p :if={@target_count == 0} id="targets-empty" class="text-sm">
            {if @target_roots == [],
              do: "No computer has reported a clone yet.",
              else: "No clone matches these filters."}
          </p>
          <ul id="target-rows" phx-update="stream" class="divide-y text-sm">
            <li
              :for={{id, row} <- @streams.targets}
              id={id}
              data-node={row.computer_id}
              class="grid items-center gap-2 py-3 sm:grid-cols-[1fr_1fr_auto]"
            >
              <div class="min-w-0">
                <p class="font-medium break-all">{row.repository || "Unknown repository"}</p>
                <span :if={row.copies > 1} class="text-xs text-amber-700 dark:text-amber-400">
                  {row.copies} copies across all roots
                </span>
              </div>
              <div class="min-w-0">
                <.link
                  navigate={~p"/computers/#{row.computer_id}"}
                  class="font-medium break-all underline underline-offset-4"
                >
                  {row.computer}
                </.link>
                <p class="break-all text-muted-foreground">{row.folder}</p>
              </div>
              <div class="space-y-1 sm:text-right">
                <.badge variant="outline">{Inventory.label(row.status)}</.badge>
                <p class="text-xs text-muted-foreground">
                  Rex {String.replace(row.rex, "_", " ")} · {read_time(row.read_at)}
                </p>
              </div>
            </li>
          </ul>
          <.button
            :if={@target_count > @target_limit}
            id="more-targets"
            variant="outline"
            size="sm"
            phx-click="more"
          >
            Show more clones
          </.button>
        </.card_content>
      </.card>

      <.dialog :if={@adding?} id="add-computer-dialog" open={true} on-close="close">
        <.dialog_content class="max-h-[90vh] overflow-y-auto">
          <.dialog_header>
            <.dialog_title>Add a computer</.dialog_title>
            <.dialog_description :if={@work.server?}>
              The connector of the computer needs this address of the server:
              <code>{Koba.ServerMode.origin()}</code>
            </.dialog_description>
            <.dialog_description :if={!@work.server?}>
              In this version, the connector must be on the computer of this Koba. Another computer
              cannot connect.
            </.dialog_description>
          </.dialog_header>

          <.form :if={!@code} for={@form} id="add-computer-form" phx-submit="add" class="space-y-4">
            <label class="block space-y-1 text-sm">
              <span class="font-medium">Name</span>
              <.input
                type="text"
                id="computer-name"
                name="computer[name]"
                value={@form[:name].value}
                maxlength="40"
                autocomplete="off"
              />
            </label>
            <p
              :for={{text, _} <- @form[:name].errors}
              role="alert"
              class="text-sm text-red-700 dark:text-red-400"
            >
              {text}
            </p>
            <.dialog_footer>
              <.button type="submit" phx-disable-with="Making…">Make a code</.button>
            </.dialog_footer>
          </.form>

          <div :if={@code} id="computer-code" class="space-y-4 text-sm">
            <p>The code for <strong class="break-words">{@code.name}</strong>:</p>
            <p class="rounded-md bg-muted px-3 py-4 text-center font-mono text-lg tracking-wider sm:text-2xl">
              {@code.text}
            </p>
            <p class="text-muted-foreground">
              It works one time, until {local_time(@code.expires_at)}. Koba does not show it again.
            </p>
            <p>
              Write <code>~/.koba/connector.json</code>
              first, as <code>README.md</code>
              says. Then use this command, and write the code when it asks:
            </p>
            <pre class="overflow-x-auto rounded-md bg-muted p-3 text-xs">mise exec -- mix koba.connector --add</pre>
          </div>
        </.dialog_content>
      </.dialog>
    </Layouts.app>
    """
  end
end
