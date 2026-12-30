defmodule KobaWeb.FieldsLive do
  @moduledoc "The missing types and assignees of the issues of each repository. See `Koba.Upkeep.Fill`."
  use KobaWeb, :live_view

  alias Koba.Upkeep.Fill

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Fill.subscribe()
    {:ok, socket |> assign(page_title: "Missing fields", busy: nil) |> load()}
  end

  @impl true
  def handle_info(:field_fills, socket), do: {:noreply, load(socket)}

  def handle_info({:ran, result}, socket),
    do: {:noreply, socket |> assign(busy: nil) |> said(result) |> load()}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  # A server starts no program and changes nothing there. See `docs/specs/k36-sign-in-to-the-server.md`.
  def handle_event(_event, _params, %{assigns: %{work: %{server?: true}}} = socket),
    do: {:noreply, put_flash(socket, :error, Koba.ServerMode.text())}

  def handle_event("run", %{"repository" => repository} = params, socket) do
    if repository in Fill.repositories() do
      page = self()
      dry? = params["dry"] == "true"

      # GitHub can need some seconds for 200 issues, and the page must not wait.
      Task.Supervisor.start_child(Koba.Work.Programs, fn ->
        send(page, {:ran, Fill.run(repository, dry: dry?)})
      end)

      {:noreply, assign(socket, busy: repository)}
    else
      {:noreply, put_flash(socket, :error, "Koba does not know this repository.")}
    end
  end

  def handle_event("accept", %{"id" => id}, socket), do: act(socket, Fill.accept(entry_id(id)))
  def handle_event("back", %{"id" => id}, socket), do: act(socket, Fill.take_back(entry_id(id)))
  def handle_event("leave", %{"id" => id}, socket), do: act(socket, Fill.leave_out(entry_id(id)))

  defp act(socket, {:ok, _}), do: {:noreply, load(socket)}
  defp act(socket, {:error, text}), do: {:noreply, put_flash(socket, :error, text)}

  defp said(socket, {:error, text, _run}), do: put_flash(socket, :error, text)
  defp said(socket, _result), do: socket

  defp entry_id(id) do
    case Integer.parse(to_string(id)) do
      {number, ""} -> number
      _ -> 0
    end
  end

  defp load(socket) do
    groups =
      for repository <- Fill.repositories() do
        runs = Fill.runs(repository, 5)
        %{name: repository, run: List.first(runs), accepted?: Fill.accepted?(repository)}
      end

    assign(socket, groups: groups)
  end

  defp count(run, states), do: Enum.count(run.changes, &(&1.state in states))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Missing fields</h1>
        <p class="text-sm text-muted-foreground">
          Koba fills in the type of an issue from its labels, and the assignee of a finished issue from the
          commit or the pull request that closed it. It only adds, and it uses only the types that exist. The
          first run of a repository writes nothing before you accept it. After that, the sure changes go by
          themselves.
        </p>
      </div>

      <p :if={@groups == []} class="text-sm text-muted-foreground">
        Koba has no repository with issues on GitHub.
      </p>

      <.card :for={group <- @groups} id={"fields-#{String.replace(group.name, ~r/[^\w-]+/, "-")}"}>
        <.card_content class="space-y-3 p-6">
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h2 class="text-lg font-semibold">{group.name}</h2>
            <div class="flex items-center gap-2">
              <span :if={@busy == group.name} class="text-sm text-muted-foreground">Koba reads GitHub.</span>
              <.button
                :if={!@work.server?}
                variant="outline"
                size="sm"
                phx-click="run"
                phx-value-repository={group.name}
                phx-value-dry="true"
                disabled={@busy != nil}
              >
                Dry run
              </.button>
              <.button
                :if={!@work.server?}
                size="sm"
                phx-click="run"
                phx-value-repository={group.name}
                phx-value-dry="false"
                disabled={@busy != nil}
              >
                {if(group.accepted?, do: "Run now", else: "Make the first list")}
              </.button>
            </div>
          </div>

          <p :if={!group.run} class="text-sm text-muted-foreground">There is no run yet.</p>

          <div :if={group.run} class="space-y-2 text-sm">
            <p>
              Run of {local_time(group.run.started_at)}:
              <span :if={group.run.state == "failed"} class="text-red-700 dark:text-red-400">
                Koba could not read GitHub. {group.run.error}
              </span>
              <span :if={group.run.state == "preview" and group.run.dry}>
                a dry run. It wrote nothing.
              </span>
              <span :if={group.run.state == "preview" and not group.run.dry}>
                a list. Nothing is written before you accept it.
              </span>
              <span :if={group.run.state == "done"}>
                {count(group.run, ["changed"])} changed, {count(group.run, ["failed"])} failed, {count(
                  group.run,
                  ["question", "proposed"]
                )} for you to decide{if(group.run.by_itself, do: ", by itself", else: "")}.
              </span>
              <span :if={group.run.state == "back"}>Koba took its changes back.</span>
            </p>

            <ul class="divide-y">
              <li
                :for={change <- group.run.changes}
                id={"field-change-#{change.id}"}
                class="flex flex-wrap items-baseline gap-x-2 gap-y-1 py-1.5"
              >
                <a href={change.url} class="font-medium underline-offset-4 hover:underline">
                  #{change.number}
                </a>
                <span class="min-w-0 break-words">{change.title}</span>
                <span :if={change.value} class="font-medium">{change.field}: {change.value}</span>
                <span :if={!change.value} class="font-medium">{change.field}: not known</span>
                <.badge variant="outline">{Fill.words(change.state)}</.badge>
                <span class="text-muted-foreground">{change.reason}</span>
                <span :if={change.note} class="text-muted-foreground">{change.note}</span>
                <.button
                  :if={
                    !@work.server? and group.run.state == "preview" and
                      change.state in ["proposed", "question"]
                  }
                  variant="outline"
                  size="sm"
                  phx-click="leave"
                  phx-value-id={change.id}
                >
                  Leave out
                </.button>
              </li>
            </ul>
            <p
              :if={group.run.changes == [] and group.run.state != "failed"}
              class="text-muted-foreground"
            >
              Nothing is missing that Koba can see.
            </p>

            <.button
              :if={
                !@work.server? and group.run.state == "preview" and not group.run.dry and
                  count(group.run, ["proposed"]) > 0
              }
              id={"fields-accept-#{group.run.id}"}
              size="sm"
              phx-click="accept"
              phx-value-id={group.run.id}
              data-confirm="Koba then writes the proposed changes to GitHub."
            >
              Accept the proposed changes
            </.button>
            <.button
              :if={!@work.server? and group.run.state == "done" and count(group.run, ["changed"]) > 0}
              id={"fields-back-#{group.run.id}"}
              variant="outline"
              size="sm"
              phx-click="back"
              phx-value-id={group.run.id}
              data-confirm="Koba then removes what this run added on GitHub."
            >
              Take back the changes of this run
            </.button>
          </div>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
