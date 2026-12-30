defmodule KobaWeb.ComputersLive do
  @moduledoc "This computer and the other ones, and the code that adds one. See `docs/specs/k34-many-computers.md`."
  use KobaWeb, :live_view

  alias Koba.Computers
  alias Koba.Computers.{Connections, Inventory, Recovery}
  alias Koba.Sandbox.Machines
  alias Koba.Work.Environment

  @page 25

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Computers.subscribe()
      Machines.subscribe()
      Process.send_after(self(), :inventory_age, :timer.minutes(1))
    end

    {:ok,
     socket
     |> assign(page_title: "Computers", adding?: false, code: nil, form: form())
     |> assign(busy: nil, environment_form: to_form(%{"repository" => "", "number" => ""}))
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
    |> environments()
    |> inventory()
  end

  # A server has no environment: it starts no program, and the worktrees are on other computers.
  defp environments(%{assigns: %{work: %{server?: true}}} = socket),
    do:
      assign(socket,
        environments: [],
        leftovers: [],
        machine_engine: nil,
        machine_engines: [],
        images: [],
        waiting: [],
        machine_form: nil
      )

  defp environments(socket) do
    leftovers =
      Enum.map(Environment.leftovers(), &Map.put(&1, :kind, "folder")) ++
        Enum.map(Machines.leftovers(), &Map.put(&1, :kind, "machine"))

    assign(socket,
      environments: Machines.list(),
      leftovers: leftovers,
      machine_engine: Machines.engine(),
      machine_engines: Machines.engines(),
      images: Koba.Sandbox.Images.list(),
      waiting: Machines.waiting(),
      machine_form:
        to_form(Map.new(Machines.settings(), fn {name, value} -> {"#{name}", value} end))
    )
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

  def handle_info(:machines_changed, socket), do: {:noreply, environments(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:environment, {:ok, result}, socket) do
    socket = socket |> assign(busy: nil) |> environments()

    case result do
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
      _ -> {:noreply, put_flash(socket, :info, "Done")}
    end
  end

  def handle_async(:environment, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(busy: nil)
     |> environments()
     |> put_flash(:error, "Koba could not complete this. Look at the list.")}
  end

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

  def handle_event(event, params, socket)
      when event in [
             "environment-create",
             "environment-sleep",
             "environment-wake",
             "environment-remove",
             "environment-settings",
             "image-remove",
             "leftover-remove"
           ] do
    cond do
      socket.assigns.work.server? ->
        {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

      socket.assigns.busy ->
        {:noreply,
         put_flash(socket, :error, "Koba works on an environment now. Wait for its end.")}

      true ->
        case job(event, params) do
          {text, job} ->
            {:noreply, socket |> assign(busy: text) |> start_async(:environment, job)}

          nil ->
            {:noreply, socket}
        end
    end
  end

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

  # The fixed messages of an environment (K34): create, sleep, wake, and remove.
  defp job("environment-create", %{"repository" => "" <> repository, "number" => "" <> number}),
    do: {"Koba makes the machine.", fn -> Machines.create(repository, number) end}

  defp job("image-remove", %{"name" => "" <> name}),
    do: {"Koba removes the image.", fn -> Koba.Sandbox.Images.remove(name) end}

  # Only the four fields of the form, each one with its limits.
  defp job("environment-settings", params) do
    with checks when checks in ~w(host machine) <- params["checks"],
         {memory, ""} when memory in 0..1_000_000 <- Integer.parse("#{params["memory_reserve"]}"),
         {disk, ""} when disk in 0..10_000_000 <- Integer.parse("#{params["disk_reserve"]}"),
         {idle, ""} when idle in 0..100_000 <- Integer.parse("#{params["idle"]}") do
      {"Koba saves the settings.",
       fn ->
         Koba.Work.save_setting(
           checks_place: checks,
           machine_memory_reserve: memory,
           machine_disk_reserve: disk,
           machine_idle: idle
         )
       end}
    else
      _ -> nil
    end
  end

  defp job("leftover-remove", %{"name" => "koba-" <> _ = name}),
    do: {"Koba removes the machine.", fn -> Machines.remove_leftover(name) end}

  defp job("leftover-remove", %{"name" => "" <> name}),
    do: {"Koba removes the folder.", fn -> Environment.remove_leftover(name) end}

  defp job("environment-" <> word, %{"slot" => "" <> slot}) do
    case {word, Integer.parse(slot)} do
      {"sleep", {slot, ""}} -> {"The machine goes to sleep.", fn -> Machines.sleep(slot) end}
      {"wake", {slot, ""}} -> {"The machine wakes.", fn -> Machines.wake(slot) end}
      {"remove", {slot, ""}} -> {"Koba removes the machine.", fn -> Machines.remove(slot) end}
      _ -> nil
    end
  end

  defp job(_event, _params), do: nil

  defp state(%{engine: nil}), do: "worktree"
  defp state(%{running: false, state: state}) when state != "sleeps", do: "stopped outside Koba"
  defp state(%{state: state}), do: state

  defp size(nil), do: "not known"

  defp size(bytes) when bytes >= 1_073_741_824,
    do: "#{Float.round(bytes / 1_073_741_824, 1)} GiB"

  defp size(bytes), do: "#{Float.round(bytes / 1_048_576, 1)} MiB"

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

      <.card :if={!@work.server?} id="environments">
        <.card_header>
          <.card_title class="text-lg">Environments of this computer</.card_title>
          <.card_description>
            A worktree with its own database, ports and temporary folder, or a virtual machine with its own
            kernel. Koba removes the environment of a worktree with the worktree.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4 text-sm">
          <p :if={@machine_engine} id="machine-engine">
            Virtual machine engine: <code>{@machine_engine}</code>. Installed engines: <span id="machine-engines">{Enum.join(@machine_engines, ", ")}</span>.
            <span :if={@machine_engine == "smolvm"}>
              Sleep saves the memory and the disk of the machine, and a wake continues its programs.
            </span>
            <span :if={@machine_engine != "smolvm"}>
              Sleep stops the machine and keeps its disk. A wake starts it again from the disk.
            </span>
          </p>
          <p :if={!@machine_engine} id="no-machine-engine" class="text-amber-700 dark:text-amber-400">
            {Machines.none()}
          </p>
          <ul
            :if={@waiting != []}
            id="environment-waiting"
            class="space-y-1 text-amber-700 dark:text-amber-400"
          >
            <li :for={row <- @waiting} id={"environment-waits-#{row.number}"}>
              <span class="font-medium">{row.repository}#{row.number}</span> {row.message}
            </li>
          </ul>
          <p :if={@busy} id="environment-busy" role="status" class="text-muted-foreground">{@busy}</p>
          <p :if={@environments == []} id="environments-empty" class="text-muted-foreground">
            This computer has no environment.
          </p>
          <ul id="environment-rows" class="divide-y">
            <li
              :for={row <- @environments}
              id={"environment-#{row.slot}"}
              data-state={state(row)}
              class="grid items-center gap-2 py-3 sm:grid-cols-[1fr_1fr_auto]"
            >
              <div class="min-w-0">
                <p class="font-medium break-all">{row.repository}#{row.number}</p>
                <p class="break-all text-muted-foreground">
                  {if row.engine, do: "#{row.engine} machine #{Machines.machine(row)}", else: row.name}
                  <span :if={row.server}>on {row.server}</span>
                </p>
              </div>
              <div class="min-w-0 text-muted-foreground">
                <.badge variant="outline">{state(row)}</.badge>
                <p :if={row.engine}>
                  RAM limit {row.memory_mib} MiB · disk {size(row.disk_bytes)}
                </p>
                <p>
                  Made {local_time(row.added_at)}<span :if={row.used_at}> · last use {local_time(
                    row.used_at
                  )}</span>
                </p>
              </div>
              <div :if={row.engine && @work.computers?} class="flex flex-wrap gap-2 sm:justify-end">
                <.button
                  :if={row.state != "sleeps"}
                  id={"environment-sleep-#{row.slot}"}
                  size="sm"
                  variant="outline"
                  disabled={@busy != nil}
                  phx-click="environment-sleep"
                  phx-value-slot={row.slot}
                >
                  Sleep
                </.button>
                <.button
                  :if={row.state == "sleeps"}
                  id={"environment-wake-#{row.slot}"}
                  size="sm"
                  variant="outline"
                  disabled={@busy != nil}
                  phx-click="environment-wake"
                  phx-value-slot={row.slot}
                >
                  Wake
                </.button>
                <.button
                  id={"environment-remove-#{row.slot}"}
                  size="sm"
                  variant="outline"
                  disabled={@busy != nil}
                  phx-click="environment-remove"
                  phx-value-slot={row.slot}
                  data-confirm="Remove this machine with its disk? Work that is only in the machine goes away."
                >
                  Remove
                </.button>
              </div>
            </li>
          </ul>
          <.form
            :if={@machine_engine && @work.computers?}
            for={@environment_form}
            id="environment-form"
            phx-submit="environment-create"
            class="grid items-end gap-3 border-t pt-4 sm:grid-cols-[1fr_1fr_auto]"
          >
            <label class="min-w-0 space-y-1">
              <span class="font-medium">Repository</span>
              <.input
                id="environment-repository"
                field={@environment_form[:repository]}
                placeholder="owner/name"
                maxlength="201"
                required
              />
            </label>
            <label class="min-w-0 space-y-1">
              <span class="font-medium">Ticket</span>
              <.input
                id="environment-number"
                field={@environment_form[:number]}
                placeholder="7 or APP-7"
                maxlength="40"
                required
              />
            </label>
            <.button type="submit" id="environment-create" disabled={@busy != nil}>
              Create a machine
            </.button>
          </.form>
        </.card_content>
      </.card>

      <.card :if={!@work.server? and @machine_engine} id="machines-settings">
        <.card_header>
          <.card_title class="text-lg">Machines of the tickets</.card_title>
          <.card_description>
            With "machine", the check programs of step 9 of a ticket run in a virtual machine of the ticket.
            The session of an agent stays in the worktree. Koba makes no machine when less than the reserve
            stays free, and the ticket waits.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4 text-sm">
          <.form
            :if={@work.computers?}
            for={@machine_form}
            id="machines-form"
            phx-submit="environment-settings"
            class="grid items-end gap-3 sm:grid-cols-[1fr_1fr_1fr_1fr_auto]"
          >
            <label class="min-w-0 space-y-1">
              <span class="font-medium">Checks run</span>
              <select
                id="machines-checks"
                name="checks"
                class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              >
                {Phoenix.HTML.Form.options_for_select(
                  [{"on this computer", "host"}, {"in a machine", "machine"}],
                  @machine_form[:checks].value
                )}
              </select>
            </label>
            <label class="min-w-0 space-y-1">
              <span class="font-medium">Memory reserve, MiB</span>
              <.input
                id="machines-memory"
                type="number"
                min="0"
                field={@machine_form[:memory_reserve]}
                required
              />
            </label>
            <label class="min-w-0 space-y-1">
              <span class="font-medium">Disk reserve, MiB</span>
              <.input
                id="machines-disk"
                type="number"
                min="0"
                field={@machine_form[:disk_reserve]}
                required
              />
            </label>
            <label class="min-w-0 space-y-1">
              <span class="font-medium">Sleep after minutes</span>
              <.input id="machines-idle" type="number" min="0" field={@machine_form[:idle]} required />
            </label>
            <.button type="submit" id="machines-save" disabled={@busy != nil}>Save</.button>
          </.form>
          <p :if={@images == []} id="images-empty" class="text-muted-foreground">
            No repository has a prepared image. Koba builds one at the first step in a machine.
          </p>
          <ul id="image-rows" class="divide-y">
            <li
              :for={image <- @images}
              id={"image-#{image.name}"}
              class="flex flex-wrap items-center justify-between gap-2 py-3"
            >
              <p class="min-w-0 break-all">
                <span class="font-medium">{image.repository}</span>
                <span class="text-muted-foreground">
                  image {image.name} · file {size(image.bytes)} · a new machine {size(
                    image.machine_bytes
                  )} · built in {image.seconds} s
                </span>
              </p>
              <.button
                :if={@work.computers?}
                id={"image-remove-#{image.name}"}
                size="sm"
                variant="outline"
                disabled={@busy != nil}
                phx-click="image-remove"
                phx-value-name={image.name}
                data-confirm="Remove this image? Koba builds it again when a step needs it."
              >
                Remove
              </.button>
            </li>
          </ul>
        </.card_content>
      </.card>

      <.card :if={!@work.server? and @leftovers != []} id="leftovers">
        <.card_header>
          <.card_title class="text-lg">Without an environment</.card_title>
          <.card_description>
            Koba made these, and no environment has them now, for example after a crash. Nothing goes away
            until you remove it.
          </.card_description>
        </.card_header>
        <.card_content>
          <ul id="leftover-rows" class="divide-y text-sm">
            <li
              :for={row <- @leftovers}
              id={"leftover-#{row.name}"}
              class="flex flex-wrap items-center justify-between gap-2 py-3"
            >
              <p class="min-w-0 break-all">
                <span class="font-medium">{row.name}</span>
                <span class="text-muted-foreground">
                  {if row.kind == "machine",
                    do: "a machine, disk #{size(row.disk_bytes)}",
                    else: "a temporary folder, last change #{local_time(row.changed_at)}"}
                </span>
              </p>
              <.button
                :if={@work.computers?}
                id={"leftover-remove-#{row.name}"}
                size="sm"
                variant="outline"
                disabled={@busy != nil}
                phx-click="leftover-remove"
                phx-value-name={row.name}
                data-confirm="Remove this? It belongs to no ticket."
              >
                Remove
              </.button>
            </li>
          </ul>
        </.card_content>
      </.card>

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
