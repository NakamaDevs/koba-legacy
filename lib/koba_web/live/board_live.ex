defmodule KobaWeb.BoardLive do
  @moduledoc """
  The board of one repository: what Koba proposes, what the owner accepts, and the earlier runs. Only this page can
  start a change on GitHub. See `docs/specs/k44-keep-the-board-current.md`.
  """
  use KobaWeb, :live_view

  alias Koba.{Tasks, Upkeep, Workspace}
  alias Koba.Tasks.Watch
  alias Koba.Upkeep.Proposal
  alias KobaWeb.Refresh

  @impl true
  def mount(%{"owner" => owner, "name" => name}, session, socket) do
    repository = "#{owner}/#{name}"
    task = Upkeep.task(repository)

    if connected?(socket) do
      Tasks.subscribe()
      Workspace.subscribe()
    end

    socket =
      assign(socket,
        page_title: "Board of #{repository}",
        repository: repository,
        task: task,
        origin: session["origin"],
        preview_id: nil,
        on: MapSet.new(),
        values: %{}
      )

    if task == nil and not socket.assigns.work.server?,
      do:
        {:ok,
         socket
         |> put_flash(:error, "koba.json has no board for #{repository}")
         |> push_navigate(to: ~p"/tasks")},
      else: {:ok, load(socket)}
  end

  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{server?: true}}} = socket),
    do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  # The selection stays in the page, so everybody can look at it.
  def handle_event("choose", params, socket) do
    %{preview: preview, values: old, on: before} = socket.assigns
    sent = params["rows"] || %{}

    values =
      Map.new(old, fn {id, value} -> {id, to_string(sent["#{id}"]["value"] || value)} end)

    on =
      for {id, value} <- values,
          # The first value of a row also selects it.
          sent["#{id}"]["on"] == "true" or (old[id] == "" and value != "" and id not in before),
          into: MapSet.new(),
          do: id

    {:noreply, socket |> assign(values: values) |> select(preview, on)}
  end

  def handle_event(_event, _params, %{assigns: %{work: %{allowed?: false}}} = socket) do
    text =
      "Koba does not know you, so it changes nothing. Open it on this computer, or sign in to Tailscale as a person."

    {:noreply, put_flash(socket, :error, text)}
  end

  def handle_event("all", _params, %{assigns: %{preview: preview, values: values}} = socket) do
    on =
      for row <- preview.rows,
          row.mark == nil,
          value?(row, values),
          into: MapSet.new(),
          do: row.id

    {:noreply, select(socket, preview, MapSet.union(socket.assigns.on, on))}
  end

  def handle_event("none", _params, socket),
    do: {:noreply, select(socket, socket.assigns.preview, MapSet.new())}

  # What the form sends counts, because it is what the owner saw.
  def handle_event("accept", params, socket) do
    values =
      for {id, %{"on" => "true"} = row} <- params["rows"] || %{},
          into: %{},
          do: {row_id(id), to_string(row["value"])}

    done(socket, Upkeep.accept(row_id(params["preview"]), values, origin(socket)))
  end

  def handle_event("leave-out", %{"id" => id}, socket),
    do: done(socket, Upkeep.leave_out(row_id(id), origin(socket)))

  def handle_event("rest", %{"id" => id}, socket),
    do: done(socket, Upkeep.rest(row_id(id), origin(socket)))

  def handle_event("take-back", %{"id" => id}, socket),
    do: done(socket, Upkeep.take_back(row_id(id), origin(socket)))

  def handle_event("show-again", %{"id" => id}, socket),
    do: done(socket, Upkeep.show_again(socket.assigns.repository, id))

  def handle_event("rules", %{"text" => text}, socket) do
    case Upkeep.accept_rules(socket.assigns.repository, text, origin(socket)) do
      :ok ->
        socket = put_flash(socket, :info, "Koba uses these rules for the next preview")
        {:noreply, socket |> assign(rules_text: nil, rules_error: nil) |> load()}

      {:error, message} ->
        {:noreply, assign(socket, rules_text: text, rules_error: message)}
    end
  end

  def handle_event("run", _params, socket),
    do: done(socket, Upkeep.start(socket.assigns.repository))

  def handle_event("stop", _params, socket) do
    if run = socket.assigns.run, do: done(socket, Tasks.stop(run.id)), else: {:noreply, socket}
  end

  def handle_event("dismiss", %{"id" => id}, socket) do
    Watch.dismiss(id)
    {:noreply, load(socket)}
  end

  @impl true
  def handle_info({:task_changed, _}, socket), do: {:noreply, Refresh.soon(socket, &load/1)}
  def handle_info(:refresh, socket), do: {:noreply, Refresh.due(socket, &load/1)}

  def handle_info(:workspace_observed, socket) do
    task = Upkeep.task(socket.assigns.repository) || socket.assigns.task
    {:noreply, socket |> assign(task: task) |> load()}
  end

  defp done(socket, {:error, message}),
    do: {:noreply, socket |> load() |> put_flash(:error, message)}

  defp done(socket, _ok), do: {:noreply, socket |> clear_flash() |> load()}

  # An ID that the browser changed finds nothing.
  defp row_id(text) do
    case Integer.parse(to_string(text)) do
      {number, ""} when number in 0..9_000_000_000_000 -> number
      _ -> 0
    end
  end

  defp origin(socket) do
    case socket.assigns.origin do
      "local" -> "this computer"
      "person" -> "a person of Tailscale"
      _ -> "another way"
    end
  end

  defp load(%{assigns: %{task: nil}} = socket), do: socket

  defp load(%{assigns: %{task: task, repository: repository}} = socket) do
    preview = Upkeep.current(repository)
    job = Upkeep.job(repository)

    runs_before =
      for run <- Upkeep.runs(repository), preview == nil or run.id != preview.id, do: run

    socket
    |> assign(
      preview: preview,
      history: runs_before,
      left_out: Upkeep.left_out(repository),
      own: with(%{file_found: true} <- Upkeep.own_rules(repository), do: nil),
      run: job,
      busy?: Upkeep.busy?(repository),
      next: Tasks.next(task, job, Tasks.paused?(task["id"])),
      alerts: Enum.filter(Watch.open_alerts(), &(&1.task_id == task["id"]))
    )
    |> assign_new(:rules_text, fn -> nil end)
    |> assign_new(:rules_error, fn -> nil end)
    |> first_selection(preview)
  end

  # The same preview keeps the selection of the owner.
  defp first_selection(%{assigns: %{preview_id: id}} = socket, %{id: id}), do: count(socket)

  defp first_selection(socket, preview) do
    rows = if preview, do: preview.rows, else: []
    values = Map.new(rows, &{&1.id, Upkeep.value_text(&1.after)})
    on = for row <- rows, Proposal.selected?(row), into: MapSet.new(), do: row.id
    socket |> assign(preview_id: preview && preview.id, values: values) |> select(preview, on)
  end

  # A row goes out together with the one that it needs.
  defp select(socket, nil, _on), do: socket |> assign(on: MapSet.new()) |> count()

  defp select(socket, preview, on) do
    values = socket.assigns.values
    good = for row <- preview.rows, row.id in on, value?(row, values), do: row

    keys =
      for row <- good,
          values[row.id] == Upkeep.value_text(row.after),
          do: {row.item["id"], row.key}

    on =
      for row <- good,
          row.needs == nil or {row.item["id"], row.needs} in keys,
          into: MapSet.new(),
          do: row.id

    socket |> assign(on: on) |> count()
  end

  defp value?(row, values), do: row.possible and (row.field == "assignee" or values[row.id] != "")

  defp count(%{assigns: %{preview: nil}} = socket), do: assign(socket, counts: [], items: 0)

  defp count(%{assigns: %{preview: preview, on: on, values: values}} = socket) do
    rows = for row <- preview.rows, row.id in on, do: %{row | after: [values[row.id]]}

    assign(socket,
      items: rows |> Enum.uniq_by(& &1.item["id"]) |> length(),
      counts:
        for {field, name} <- [{"milestone", "Milestone"}, {"status", "Status"}],
            preview.counts[field] do
          {field, name, Proposal.counts(preview.counts, rows, field)}
        end
    )
  end

  @impl true
  def render(%{task: nil} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <.back_to_tasks />
      <h1 class="text-2xl font-semibold tracking-tight">Board of {@repository}</h1>
      <.no_work_here :if={@work.server?} />
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div class="flex flex-wrap items-start justify-between gap-4">
        <div class="max-w-2xl min-w-0 space-y-1">
          <.back_to_tasks />
          <h1 class="text-2xl font-semibold tracking-tight break-words">Board of {@repository}</h1>
          <p class="text-sm text-muted-foreground">{Tasks.about(@task)}</p>
          <p id="schedule" class="text-sm">
            {Tasks.schedule_text(@task)}.<span :if={@next}> Next time: {local_time(@next)}.</span>
          </p>
        </div>
        <div :if={@work.allowed?} class="flex gap-2">
          <.button
            :if={@run && @run.state == "running"}
            id="stop"
            variant="destructive"
            phx-click="stop"
          >
            <.lucide name="lucide-square" class="mr-1.5 size-4" /> Stop
          </.button>
          <.button id="run" phx-click="run" disabled={@busy?}>
            <.lucide name="lucide-play" class="mr-1.5 size-4" /> Make a new preview
          </.button>
        </div>
      </div>

      <.task_alerts alerts={@alerts} act?={@work.allowed?} />
      <.board_progress
        :if={@run}
        run={@run}
        steps={Tasks.steps(@task) ++ [{"back", Tasks.step_name("back")}]}
        error={if @preview && @preview.error, do: nil, else: @run.error}
      />

      <.board_rules
        :if={@own && (@own.accepted_at == nil or @preview == nil or @preview.state != "running")}
        own={@own}
        text={@rules_text}
        error={@rules_error}
        act?={@work.allowed?}
      />

      <.board_preview
        :if={@preview && @preview.state in ["open", "empty"]}
        preview={@preview}
        on={@on}
        values={@values}
        counts={@counts}
        items={@items}
        busy?={@busy?}
        act?={@work.allowed?}
      />
      <.board_run
        :if={@preview && @preview.state in ["running", "done", "stopped", "interrupted"]}
        preview={@preview}
        busy?={@busy?}
        act?={@work.allowed?}
      />
      <p
        :if={@run == nil or (@preview == nil and @own == nil and @run.state != "running")}
        id="no-preview"
        class="text-sm text-muted-foreground"
      >
        There is no preview yet.
      </p>
      <p
        :if={@preview && @preview.state == "left_out"}
        id="all-left-out"
        class="text-sm text-muted-foreground"
      >
        You left out all changes of the last preview.
      </p>

      <.board_left_out
        :if={@left_out != []}
        rows={@left_out}
        busy?={@busy?}
        act?={@work.allowed?}
      />

      <.card :if={@history != []} id="history">
        <.card_header>
          <.card_title class="text-lg">Earlier runs</.card_title>
          <.card_description>Each run stays here, with its rules and its results.</.card_description>
        </.card_header>
        <.card_content class="space-y-3">
          <details
            :for={run <- @history}
            id={"earlier-#{run.id}"}
            phx-mounted={JS.ignore_attributes("open")}
            class="rounded-lg border p-3"
          >
            <summary class="cursor-pointer text-sm font-medium">
              {local_time(run.created_at)}: {board_report(run)}
            </summary>
            <div class="pt-4">
              <.board_result preview={run} busy?={@busy?} act?={@work.allowed?} />
            </div>
          </details>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end

  defp back_to_tasks(assigns) do
    ~H"""
    <.link
      navigate={~p"/tasks"}
      class="inline-flex items-center gap-1 text-sm text-muted-foreground hover:text-foreground"
    >
      <.lucide name="lucide-arrow-left" class="size-3.5" /> Tasks
    </.link>
    """
  end
end
