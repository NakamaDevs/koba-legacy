defmodule KobaWeb.SimulatorLive do
  @moduledoc """
  The simulated outside world of a local pilot: what Koba wrote, what the simulator could not answer, and the
  state of GitHub, Linear and Discord. See `Koba.Simulator` and `docs/local.md`.
  """
  use KobaWeb, :live_view

  alias Koba.Simulator
  alias Koba.Simulator.World

  @impl true
  def mount(_params, _session, socket) do
    on? = Simulator.on?() and Process.whereis(World) != nil
    if on? and connected?(socket), do: World.subscribe()
    {:ok, socket |> assign(page_title: "Simulator", on?: on?) |> load()}
  end

  @impl true
  def handle_event("reset", _params, %{assigns: %{on?: true}} = socket) do
    Simulator.reset()
    {:noreply, socket |> load() |> put_flash(:info, "The simulator has its seed again")}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info(:simulator_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp load(%{assigns: %{on?: false}} = socket), do: assign(socket, state: nil)
  defp load(socket), do: assign(socket, state: Simulator.state())

  defp detail(detail) when detail in [nil, %{}], do: ""
  defp detail(detail) when is_binary(detail), do: detail

  defp detail(detail) when is_map(detail) do
    detail
    |> Enum.reject(fn {_, value} -> value in [nil, "", []] end)
    |> Enum.map_join(", ", fn {name, value} ->
      text = if is_binary(value), do: value, else: Jason.encode!(value)
      "#{name}: #{String.slice(text, 0, 300)}"
    end)
  end

  defp time(text), do: text |> String.slice(11, 8)

  defp status(%{"board" => %{"status" => status}}) when is_binary(status), do: status
  defp status(_thing), do: "no status"

  defp linear_state(linear, issue) do
    linear["teams"]
    |> Enum.flat_map(& &1["states"])
    |> Enum.find(%{"name" => "?"}, &(&1["id"] == issue["state"]))
    |> Map.fetch!("name")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 class="text-2xl font-semibold tracking-tight">Simulator</h1>
          <p class="text-sm text-muted-foreground">
            The outside world of this pilot. Koba asks this page in place of GitHub, Linear, Discord and OSV.
          </p>
        </div>
        <.button
          :if={@on?}
          id="simulator-reset"
          type="button"
          variant="outline"
          phx-click="reset"
          data-confirm="Give the simulator its seed again? Each write of Koba goes away."
        >
          Reset the simulator
        </.button>
      </div>

      <p :if={!@on?} id="simulator-off" class="rounded-md border p-3 text-sm text-muted-foreground">
        The simulator is off. This Koba asks the real services. Start a pilot with <code>mise run pilot:local</code>.
      </p>

      <div :if={@on?} class="space-y-5">
        <.card id="simulator-writes">
          <.card_header>
            <.card_title class="text-lg">What Koba wrote ({length(@state["writes"])})</.card_title>
            <.card_description>
              The newest write is first. No write left this computer.
            </.card_description>
          </.card_header>
          <.card_content>
            <p :if={@state["writes"] == []} class="text-sm text-muted-foreground">
              Koba wrote nothing yet.
            </p>
            <ul class="divide-y text-sm">
              <li :for={write <- @state["writes"]} class="flex flex-wrap gap-x-3 gap-y-0.5 py-1.5">
                <time class="font-mono text-xs text-muted-foreground">{time(write["at"])}</time>
                <span class="font-medium">{write["service"]}</span>
                <span>{write["action"]}</span>
                <code class="text-xs break-all">{write["target"]}</code>
                <span class="w-full break-words text-muted-foreground">{detail(write["detail"])}</span>
              </li>
            </ul>
          </.card_content>
        </.card>

        <.card id="simulator-unknown">
          <.card_header>
            <.card_title class="text-lg">
              Requests without an answer ({length(@state["unknown"])})
            </.card_title>
            <.card_description>
              The simulator does not know these requests. Each one is a gap of the simulator, and Koba got an error.
            </.card_description>
          </.card_header>
          <.card_content>
            <p :if={@state["unknown"] == []} class="text-sm text-muted-foreground">No gap yet.</p>
            <ul class="divide-y text-sm">
              <li :for={entry <- @state["unknown"]} class="py-1.5">
                <time class="font-mono text-xs text-muted-foreground">{time(entry["at"])}</time>
                <span class="font-medium">{entry["service"]}</span>
                <pre class="mt-1 max-h-40 overflow-auto rounded bg-muted p-2 text-xs whitespace-pre-wrap">{entry["text"]}</pre>
              </li>
            </ul>
          </.card_content>
        </.card>

        <.card id="simulator-github">
          <.card_header>
            <.card_title class="text-lg">GitHub</.card_title>
            <.card_description>The account of this Koba is {@state["viewer"]}.</.card_description>
          </.card_header>
          <.card_content class="space-y-4">
            <section
              :for={{_, repository} <- Enum.sort(@state["github"]["repositories"])}
              id={"simulator-" <> World.slug(repository["name"])}
              class="text-sm"
            >
              <h3 class="font-semibold">{repository["name"]}</h3>
              <p class="text-xs text-muted-foreground">
                Releases: {Enum.map_join(repository["releases"], ", ", & &1["tag"])}
                <span :if={repository["releases"] == []}>none</span>
              </p>
              <ul class="mt-1 space-y-0.5">
                <li :for={issue <- repository["issues"]}>
                  <span class="font-mono text-xs">#{issue["number"]}</span>
                  {issue["title"]}
                  <span class="text-xs text-muted-foreground">
                    {String.downcase(issue["state"])}, {status(issue)}, assignees: {Enum.join(
                      issue["assignees"],
                      ", "
                    )}<span :if={issue["assignees"] == []}>nobody</span>, {length(issue["comments"])} comments, agent: {issue[
                      "scenario"
                    ]}
                  </span>
                </li>
                <li :for={pull <- repository["pulls"]}>
                  <span class="font-mono text-xs">PR #{pull["number"]}</span>
                  {pull["title"]}
                  <span class="text-xs text-muted-foreground">
                    {String.downcase(pull["state"])}, by {pull["author"]}, checks: {pull["checks"] ||
                      "none"}
                  </span>
                </li>
              </ul>
            </section>
          </.card_content>
        </.card>

        <.card id="simulator-linear">
          <.card_header>
            <.card_title class="text-lg">Linear</.card_title>
            <.card_description>
              Workspace {@state["linear"]["workspace"]}. Projects: {Enum.map_join(
                @state["linear"]["projects"],
                ", ",
                & &1["name"]
              )}.
            </.card_description>
          </.card_header>
          <.card_content>
            <ul class="space-y-0.5 text-sm">
              <li :for={issue <- @state["linear"]["issues"]}>
                <span class="font-mono text-xs">{issue["identifier"]}</span>
                {issue["title"]}
                <span class="text-xs text-muted-foreground">
                  {linear_state(@state["linear"], issue)}, assignee: {issue["assignee"] || "nobody"}, {length(
                    issue["comments"]
                  )} comments
                </span>
              </li>
            </ul>
          </.card_content>
        </.card>

        <.card id="simulator-discord">
          <.card_header>
            <.card_title class="text-lg">
              Messages to Discord: {length(@state["messages"])}
            </.card_title>
            <.card_description>What Koba sent through the message service.</.card_description>
          </.card_header>
          <.card_content>
            <p :if={@state["messages"] == []} class="text-sm text-muted-foreground">
              No message yet.
            </p>
            <ul class="divide-y text-sm">
              <li :for={message <- @state["messages"]} class="py-1.5">
                <time class="font-mono text-xs text-muted-foreground">{time(message["at"])}</time>
                <span class="font-medium">thread {message["destination"]}</span>
                <p class="break-words whitespace-pre-line text-muted-foreground">
                  {message["content"]}
                </p>
              </li>
            </ul>
          </.card_content>
        </.card>
      </div>
    </Layouts.app>
    """
  end
end
