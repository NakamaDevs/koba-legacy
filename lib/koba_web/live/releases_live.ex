defmodule KobaWeb.ReleasesLive do
  @moduledoc """
  The releases: the release tasks of the queue, what went out on each day in each repository, and the faults after
  a release. See `Koba.ReleaseHistory`, `Koba.Releases`, and `Koba.Delivery.Quality`.
  """
  use KobaWeb, :live_view

  import KobaWeb.DemoComponents, only: [demo_videos: 1]
  import KobaWeb.ReleaseComponents

  alias Koba.Delivery.Quality
  alias Koba.{ReleaseHistory, Releases, Workspace}

  # The parts of a release task change without a message to this page.
  @tick 3_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      ReleaseHistory.subscribe()
      Koba.Demo.subscribe()
      Process.send_after(self(), :tick, @tick)
    end

    {:ok,
     socket |> assign(page_title: "Releases") |> load_tasks() |> load_quality() |> load_demos()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = %{
      "repository" => to_string(params["repository"]),
      "from" => to_string(params["from"]),
      "to" => to_string(params["to"]),
      "group" => if(params["group"] == "area", do: "area", else: "repository"),
      "waits" => params["waits"] != "false"
    }

    {:noreply, socket |> assign(filters: filters, form: to_form(filters)) |> load_timeline()}
  end

  @impl true
  def handle_event("filter", params, socket) do
    query =
      for key <- ~w(repository from to group),
          value = params[key],
          value not in [nil, ""],
          do: {key, value}

    query = if params["waits"] == "true", do: query, else: query ++ [{"waits", "false"}]
    {:noreply, push_patch(socket, to: ~p"/releases?#{query}", replace: true)}
  end

  def handle_event(_event, _params, %{assigns: %{work: %{allowed?: false}}} = socket) do
    text =
      KobaWeb.WorkHook.refusal(
        socket.assigns.work,
        "Koba does not know you, so it changes nothing"
      )

    {:noreply, put_flash(socket, :error, text)}
  end

  def handle_event("read", _params, socket) do
    ReleaseHistory.Poller.read()
    {:noreply, put_flash(socket, :info, "Koba reads the releases now")}
  end

  # The demo video of a release (#41). The session of the scenes costs money.
  def handle_event("demo-make", %{"release" => release} = params, socket) do
    with [repository, version] <- String.split(release, " ", parts: 2),
         {:ok, _video} <- Koba.Demo.make(repository, version, params["size"] || "1:1") do
      {:noreply, socket |> load_demos() |> put_flash(:info, "Koba makes the video now")}
    else
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
      _ -> {:noreply, put_flash(socket, :error, "Select a release first")}
    end
  end

  def handle_event("demo-remove", %{"id" => id}, socket) do
    with {id, ""} <- Integer.parse(id), do: Koba.Demo.remove(id)
    {:noreply, load_demos(socket)}
  end

  def handle_event("release-add", %{"repository" => repository} = params, socket) do
    case Releases.add(repository, %{"due" => params["due"]}) do
      {:ok, _line} ->
        {:noreply, socket |> load_tasks() |> put_flash(:info, "The release is in the queue")}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("release-again", %{"line" => id}, socket),
    do: changed(socket, Releases.again(id), "Koba tries the failed part again")

  def handle_event("release-remove", %{"line" => id}, socket),
    do: changed(socket, Releases.remove(id), "The release is not in the queue now")

  # Only this page turns the automatic mode on, because it is a permission for all later releases.
  def handle_event("release-automatic", %{"repository" => repository} = params, socket) do
    on? = params["automatic"] == "true"

    text =
      if on?,
        do: "Koba now releases #{repository} by itself",
        else: "Koba never releases #{repository} by itself"

    changed(socket, Releases.automatic(repository, on?), text)
  end

  def handle_event("fault-add", params, socket) do
    case Quality.add_fault(params) do
      {:ok, _fault} -> {:noreply, socket |> load_quality() |> put_flash(:info, "Saved")}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("fault-remove", %{"id" => id}, socket) do
    Quality.remove_fault(id)
    {:noreply, load_quality(socket)}
  end

  defp changed(socket, :ok, text),
    do: {:noreply, socket |> load_tasks() |> put_flash(:info, text)}

  defp changed(socket, {:error, text}, _text) when is_binary(text),
    do: {:noreply, socket |> load_tasks() |> put_flash(:error, text)}

  defp changed(socket, _other, _text),
    do: {:noreply, put_flash(socket, :error, "Koba could not change this now")}

  @impl true
  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, @tick)
    {:noreply, load_tasks(socket)}
  end

  def handle_info(:releases_read, socket),
    do: {:noreply, socket |> load_timeline() |> load_quality() |> load_demos()}

  def handle_info(:demo_videos_changed, socket), do: {:noreply, load_demos(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  defp load_tasks(%{assigns: %{work: %{server?: true}}} = socket),
    do: assign(socket, tasks: [], settings: %{}, clones: [])

  defp load_tasks(socket) do
    assign(socket,
      tasks: Releases.recent(),
      settings: Releases.settings(),
      clones: Workspace.clones() |> Map.keys() |> Enum.sort()
    )
  end

  defp load_demos(%{assigns: %{work: %{server?: true}}} = socket),
    do: assign(socket, demos: [], demo_releases: [])

  defp load_demos(socket),
    do: assign(socket, demos: Koba.Demo.list(), demo_releases: Koba.Demo.releases())

  defp load_timeline(%{assigns: %{filters: filters}} = socket) do
    assign(socket,
      days: filters |> ReleaseHistory.list() |> ReleaseHistory.days(),
      waiting: if(filters["waits"], do: ReleaseHistory.waiting(filters), else: []),
      repositories: ReleaseHistory.repositories(),
      read_at: ReleaseHistory.read_at()
    )
  end

  defp load_quality(socket) do
    weeks = Quality.weeks()
    assign(socket, weeks: weeks, proposal: Quality.proposal(weeks), faults: Quality.faults())
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div class="space-y-1">
          <h1 class="text-2xl font-semibold tracking-tight">Releases</h1>
          <p class="max-w-2xl text-sm text-muted-foreground">
            What went out on each day, in which repository, and what kind of work it was. Koba only reads
            the releases here. The last read was {if @read_at,
              do: Koba.Tasks.clock(@read_at),
              else: "not yet"}.
          </p>
        </div>
        <.button :if={@work.allowed?} id="releases-read" variant="outline" size="sm" phx-click="read">
          <.lucide name="lucide-refresh-cw" class="mr-2" /> Read now
        </.button>
      </div>

      <.release_tasks
        :if={!@work.server?}
        tasks={@tasks}
        repositories={@clones}
        settings={@settings}
        allowed?={@work.allowed?}
      />

      <.demo_videos
        :if={!@work.server?}
        videos={@demos}
        releases={@demo_releases}
        allowed?={@work.allowed?}
      />

      <.form
        for={@form}
        id="release-filters"
        phx-change="filter"
        phx-submit="filter"
        class="flex flex-wrap items-end gap-3 text-sm"
      >
        <label class="space-y-1">
          <span class="block font-medium">Repository</span>
          <select
            id="release-filter-repository"
            name="repository"
            class="h-9 rounded-md border border-input bg-background px-2 text-sm"
          >
            {Phoenix.HTML.Form.options_for_select(
              [{"All repositories", ""} | Enum.map(@repositories, &{&1, &1})],
              @filters["repository"]
            )}
          </select>
        </label>
        <label class="space-y-1">
          <span class="block font-medium">From</span>
          <.input type="date" name="from" id="release-filter-from" value={@filters["from"]} />
        </label>
        <label class="space-y-1">
          <span class="block font-medium">To</span>
          <.input type="date" name="to" id="release-filter-to" value={@filters["to"]} />
        </label>
        <label class="space-y-1">
          <span class="block font-medium">Group by</span>
          <select
            id="release-filter-group"
            name="group"
            class="h-9 rounded-md border border-input bg-background px-2 text-sm"
          >
            {Phoenix.HTML.Form.options_for_select(
              [{"Repository", "repository"}, {"Area of the product", "area"}],
              @filters["group"]
            )}
          </select>
        </label>
        <label class="flex h-9 items-center gap-2">
          <input type="hidden" name="waits" value="false" />
          <input
            type="checkbox"
            id="release-filter-waits"
            name="waits"
            value="true"
            checked={@filters["waits"]}
          /> Show what waits for a release
        </label>
      </.form>

      <section :if={@waiting != []} id="release-waits" class="space-y-2">
        <h2 class="text-base font-semibold">Waits for a release</h2>
        <p class="text-sm text-muted-foreground">
          This work is on the default branch, and no release has it yet.
        </p>
        <.release :for={release <- @waiting} release={release} />
      </section>

      <.timeline days={@days} group={@filters["group"]} />

      <.quality
        weeks={@weeks}
        proposal={@proposal}
        faults={@faults}
        repositories={Enum.uniq(@clones ++ @repositories)}
        allowed?={@work.allowed?}
      />
    </Layouts.app>
    """
  end
end
