defmodule KobaWeb.DependabotLive do
  @moduledoc "One Dependabot task: its updates, their reasons, and the delivery. See `Koba.Dependabot`."
  use KobaWeb, :live_view

  alias Koba.{Dependabot, Tasks}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Dependabot.find(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "This task is not in koba.json")
         |> push_navigate(to: ~p"/tasks")}

      task ->
        if connected?(socket), do: Tasks.subscribe()
        {:ok, socket |> assign(page_title: task["name"], task: task) |> load()}
    end
  end

  # This page has no check of a person. On a server, nobody starts a task.
  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{server?: true}}} = socket),
    do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  def handle_event("run", params, socket) do
    case Dependabot.start(socket.assigns.task, params["dry"] == "true") do
      {:ok, :queued} ->
        {:noreply, socket |> put_flash(:info, "The task waits for its turn") |> load()}

      {:ok, _} ->
        {:noreply, load(socket)}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("deliver", _params, socket) do
    case Dependabot.deliver(socket.assigns.task) do
      {:ok, _} -> {:noreply, load(socket)}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  @impl true
  def handle_info({:task_changed, _}, socket),
    do: {:noreply, KobaWeb.Refresh.soon(socket, &load/1)}

  def handle_info(:refresh, socket), do: {:noreply, KobaWeb.Refresh.due(socket, &load/1)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp load(%{assigns: %{task: task}} = socket) do
    {runs, _count} = Tasks.history(task["id"], 1)
    view = Dependabot.view(task["id"])

    assign(socket,
      newest: List.first(runs),
      view: view,
      result: (view && view.result) || %{},
      updates: (view && view.result["updates"]) || []
    )
  end

  defp delivery(%{"delivery" => "dry_run"}), do: "Dry run. Koba wrote nothing to GitHub."

  defp delivery(%{"delivery" => "waits"}),
    do: "Waits for you, because a merge starts a deployment here."

  defp delivery(%{"delivery" => "delivers"}), do: "Koba delivers it now."
  defp delivery(%{"delivery" => "pushed"}), do: "Pushed to the default branch."
  defp delivery(%{"delivery" => "pull_request"}), do: "One pull request has the good updates."
  defp delivery(%{"delivery" => "nothing"}), do: "There was no update to deliver."
  defp delivery(%{"delivery" => "failed", "delivery_error" => text}), do: "Failed. #{text}."
  defp delivery(_result), do: "Not delivered yet."

  defp about(update) do
    [
      "##{update["number"]}",
      update["ecosystem"] || "ecosystem not known",
      update["security"] && "security correction",
      update["major"] && "the first number changes"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(", ")
  end

  defp state_text("updated"), do: "Updated"
  defp state_text("not_updated"), do: "Not updated"
  defp state_text("replaced"), do: "Replaced"
  defp state_text("waits"), do: "Waits"
  defp state_text(_state), do: "Open"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 class="text-2xl font-semibold tracking-tight">{@task["name"]}</h1>
          <p class="text-sm text-muted-foreground">{Tasks.about(@task)}</p>
          <p id="schedule" class="text-sm">{Tasks.schedule_text(@task)}</p>
        </div>
        <div :if={!@work.server?} class="flex flex-wrap gap-2">
          <.button
            id="run"
            phx-click="run"
            disabled={@newest != nil and @newest.state == "running"}
          >
            <.lucide name="lucide-play" class="mr-1.5 size-4" /> Run now
          </.button>
          <.button
            id="dry-run"
            variant="outline"
            phx-click="run"
            phx-value-dry="true"
            disabled={@newest != nil and @newest.state == "running"}
          >
            Dry run
          </.button>
          <.link
            id="workflow"
            navigate={~p"/tasks/#{@task["id"]}"}
            class={button_variant(%{variant: "ghost", size: "default"})}
          >
            Steps and logs
          </.link>
        </div>
      </div>

      <.no_work_here :if={@work.server?} />

      <.card id="delivery">
        <.card_header>
          <.card_title class="text-lg">Delivery</.card_title>
          <.card_description :if={@view}>
            Run {@view.run.id}, {local_time(@view.run.started_at)}. Branch
            <code>{@result["branch"]}</code> in the copy of Koba.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-3 text-sm">
          <p :if={@newest && @newest.state == "running"} id="works">
            <.task_state state="running" /> A run works now.
          </p>
          <p :if={!@view} id="no-result" class="text-muted-foreground">
            No run has a result yet.
          </p>
          <p :if={@view} id="delivery-text">{delivery(@result)}</p>
          <a
            :if={@result["pull_request"]}
            id="pull-request"
            href={@result["pull_request"]}
            target="_blank"
            rel="noopener noreferrer"
            class="underline underline-offset-4"
          >{@result["pull_request"]}</a>
          <.button
            :if={@result["delivery"] == "waits" and !@work.server?}
            id="deliver"
            phx-click="deliver"
            data-confirm="Koba pushes the branch and writes to GitHub. A merge then starts a deployment."
          >
            Deliver
          </.button>
        </.card_content>
      </.card>

      <.card :if={@updates != []} id="updates">
        <.card_header>
          <.card_title class="text-lg">Updates</.card_title>
          <.card_description>
            {Enum.count(@updates, &(&1["state"] == "updated"))} of {plural(length(@updates), "update")} are on the branch.
          </.card_description>
        </.card_header>
        <.card_content class="relative overflow-x-auto">
          <.table id="update-table">
            <.table_header>
              <.table_row>
                <.table_head>Package</.table_head>
                <.table_head>Versions</.table_head>
                <.table_head>State</.table_head>
                <.table_head>Reason</.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row :for={update <- @updates} id={"update-#{update["number"]}"}>
                <.table_cell class="min-w-48">
                  <a
                    href={update["url"]}
                    target="_blank"
                    rel="noopener noreferrer"
                    class="font-medium underline-offset-4 hover:underline"
                  >{update["package"] || update["title"]}</a>
                  <p class="text-xs text-muted-foreground">
                    {about(update)}
                  </p>
                </.table_cell>
                <.table_cell class="whitespace-nowrap">
                  {update["from"]} → {update["to"]}
                </.table_cell>
                <.table_cell class="whitespace-nowrap" data-state={update["state"]}>
                  {state_text(update["state"])}
                </.table_cell>
                <.table_cell class="break-words">{update["reason"]}</.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </.card_content>
      </.card>

      <.card :if={@result["report"]} id="report">
        <.card_header>
          <.card_title class="text-lg">Report</.card_title>
          <.card_description>The text of the pull request.</.card_description>
        </.card_header>
        <.card_content class="prose prose-sm max-w-none dark:prose-invert">
          {KobaWeb.Markdown.html(@result["report"])}
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
