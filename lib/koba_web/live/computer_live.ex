defmodule KobaWeb.ComputerLive do
  @moduledoc "The clones and the worktrees of another computer. See `docs/specs/k34-many-computers.md`."
  use KobaWeb, :live_view

  alias Koba.Computers
  alias Koba.Computers.{Connections, Message, Recovery}

  @reasons %{
    "unknown_folder" => "It does not have this clone in the folders of its file any more.",
    "file_error" => "Its file connector.json has an error. Its terminal says which one.",
    "read_failed" => "It could not read its folders. Its terminal says why.",
    "unknown_message" => "It does not know this request. Use the same version of Koba on both.",
    "wrong_message" => "It does not know this request. Use the same version of Koba on both."
  }

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket), do: Computers.subscribe()

    case Computers.get(id) do
      nil -> {:ok, gone(socket)}
      computer -> {:ok, put_computer(socket, computer)}
    end
  end

  defp put_computer(socket, computer) do
    connected = Connections.list()

    assign(socket,
      page_title: computer.name,
      computer: computer,
      connected?: computer.id in connected,
      steps: Koba.Computers.Steps.list(computer.id),
      recovery: Recovery.page(computer, connected)
    )
  end

  defp gone(socket),
    do:
      socket
      |> put_flash(:info, "Koba does not have this computer")
      |> push_navigate(to: ~p"/computers")

  @impl true
  def handle_info(:computers_changed, socket) do
    case Computers.get(socket.assigns.computer.id) do
      nil -> {:noreply, gone(socket)}
      computer -> {:noreply, put_computer(socket, computer)}
    end
  end

  def handle_info({:computer_refused, id, reason}, %{assigns: %{computer: %{id: id}}} = socket),
    do:
      {:noreply,
       put_flash(
         socket,
         :error,
         "The computer refused. #{@reasons[reason] || Koba.Computers.Steps.reason_text(reason)}"
       )}

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{computers?: false}}} = socket),
    do: {:noreply, put_flash(socket, :error, "Koba does not know you, so it changes nothing")}

  def handle_event("read", _params, socket), do: ask(socket, "read", %{})

  def handle_event("read-folder", %{"folder" => folder}, socket),
    do: ask(socket, "read_folder", %{folder: folder})

  # This ends only the saved record. It starts no repair, no restart, and no power action.
  def handle_event("end-recovery", _params, socket) do
    computer = socket.assigns.computer

    socket =
      case Recovery.resolve(computer.id) do
        {:ok, _record} ->
          put_flash(socket, :info, "The open record is ended. Its result stays not known.")

        {:error, :none} ->
          put_flash(socket, :info, "No record is open")

        {:error, :server_mode} ->
          put_flash(socket, :error, "A server of Koba keeps no records of recovery")

        _error ->
          put_flash(socket, :error, "Koba could not save the end of the record. Try again.")
      end

    {:noreply, put_computer(socket, computer)}
  end

  # A step of a ticket on this computer. See `Koba.Computers.Steps`.
  def handle_event("step-start", params, socket) do
    case Koba.Computers.Steps.start(socket.assigns.computer, params) do
      {:ok, _step, :sent} -> {:noreply, put_flash(socket, :info, "The computer has the step")}
      {:ok, _step, {:waits, text}} -> {:noreply, put_flash(socket, :info, text)}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("step-" <> action, %{"step" => id} = params, socket)
      when action in ~w(follow stop text) do
    step = Koba.Computers.Steps.get(id)

    result =
      cond do
        step == nil or step.computer_id != socket.assigns.computer.id ->
          {:error, "Koba does not have this step"}

        action == "follow" ->
          Koba.Computers.Steps.follow(step)

        action == "stop" ->
          Koba.Computers.Steps.stop(step)

        action == "text" ->
          Koba.Computers.Steps.text(step, params["text"])
      end

    case result do
      :ok -> {:noreply, put_flash(socket, :info, "The computer has the request")}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("remove", _params, socket) do
    name = socket.assigns.computer.name
    Computers.remove(socket.assigns.computer.id)

    {:noreply,
     socket |> put_flash(:info, "#{name} is removed") |> push_navigate(to: ~p"/computers")}
  end

  # An event with a name that this page does not know changes nothing, and the page stays.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp ask(socket, name, fields) do
    fields = Map.put(fields, :id, Ecto.UUID.generate())

    case Koba.Computers.Compatibility.ask(socket.assigns.computer, name, fields) do
      :ok -> {:noreply, put_flash(socket, :info, "The computer reads it now")}
      {:error, {:incompatible, text}} -> {:noreply, put_flash(socket, :error, text)}
      _ -> {:noreply, put_flash(socket, :error, "The computer is not connected")}
    end
  end

  # Nil says that Git gave no good answer, and never "no changes" or "none".
  defp changes(nil), do: "changes not known"
  defp changes(0), do: "no changes"
  defp changes(number), do: plural(number, "changed file")

  defp branch(%{"branch" => nil, "changes" => nil}), do: "branch not known"
  # Nil also says that no message can have this name.
  defp branch(item), do: item["branch"] || "no known branch"

  defp last_commit(%{"last_commit_at" => "none"}), do: "none"

  # An old row can have a time that no message can have now.
  defp last_commit(%{"last_commit_at" => text}) do
    if time = Message.time(text), do: local_time(time), else: "not known"
  end

  defp record_time(%{"at" => text}) do
    case DateTime.from_iso8601(to_string(text)) do
      {:ok, time, _} -> local_time(time)
      _ -> "time not known"
    end
  end

  defp tone(:current), do: "text-emerald-700 dark:text-emerald-400"
  defp tone(_status), do: "text-amber-700 dark:text-amber-400"

  attr :recovery, :map, required: true
  attr :allowed?, :boolean, required: true

  defp recovery(assigns) do
    ~H"""
    <.card id="recovery">
      <.card_header>
        <.card_title class="text-lg">Recovery</.card_title>
        <.card_description>
          Koba reads the state of this computer and says what to check. It starts no restart and no power action.
        </.card_description>
      </.card_header>
      <.card_content class="space-y-4 text-sm">
        <dl class="grid gap-x-6 gap-y-2 sm:grid-cols-[auto_1fr]">
          <dt class="text-muted-foreground">Cause</dt>
          <dd
            id="recovery-cause"
            data-status={@recovery.status}
            class={["font-medium", tone(@recovery.status)]}
          >
            <.lucide
              name={
                if @recovery.status == :current,
                  do: "lucide-circle-check",
                  else: "lucide-triangle-exclamation-point"
              }
              class="mr-1 size-4 align-text-bottom"
            />{@recovery.cause}
          </dd>
          <dt class="text-muted-foreground">Next check</dt>
          <dd id="recovery-next">{@recovery.next_step}</dd>
        </dl>

        <.alert :if={@recovery.open} id="recovery-open">
          <.lucide name="lucide-triangle-exclamation-point" />
          <.alert_title>An attempt has a start and no end</.alert_title>
          <.alert_description class="space-y-3">
            <p>
              The attempt <code class="break-all">{@recovery.open["id"]}</code>
              started at {record_time(@recovery.open)}. Koba does not know its result, so this computer
              gets no other attempt. Check the computer first. Then end the record.
            </p>
            <.button
              :if={@allowed?}
              id="end-recovery"
              size="sm"
              variant="outline"
              phx-click="end-recovery"
              data-confirm="End the open record? Its result stays not known."
            >
              End the record
            </.button>
          </.alert_description>
        </.alert>

        <p :if={@recovery.problem} id="recovery-problem" class="text-amber-700 dark:text-amber-400">
          {@recovery.problem}
        </p>

        <div class="space-y-2">
          <h3 class="font-medium">History ({length(@recovery.records)})</h3>
          <p :if={@recovery.records == []} id="recovery-empty" class="text-muted-foreground">
            No attempt is saved for this computer.
          </p>
          <ol :if={@recovery.records != []} id="recovery-history" class="divide-y">
            <li
              :for={record <- @recovery.records}
              id={"recovery-record-" <> Base.url_encode64(to_string(record["id"]), padding: false)}
              data-record-state={record["state"]}
              class="space-y-1 py-2 first:pt-0 last:pb-0"
            >
              <p class="flex flex-wrap items-baseline gap-x-3">
                <time class="text-muted-foreground tabular-nums">{record_time(record)}</time>
                <span class="font-medium">{Recovery.result(record)}</span>
              </p>
              <p :if={record["report"]} class="text-muted-foreground [overflow-wrap:anywhere]">
                {Recovery.cause(record["report"]["status"])} · target {record["report"]["action"]} · {plural(
                  record["report"]["attempts"] || 0,
                  "attempt"
                )} · {record["report"]["next_step"]}
              </p>
            </li>
          </ol>
        </div>
      </.card_content>
    </.card>
    """
  end

  attr :item, :map, required: true

  defp facts(assigns) do
    ~H"""
    <p class="flex flex-wrap items-center gap-x-3 gap-y-1 text-sm text-muted-foreground">
      <span class="flex min-w-0 items-center gap-1 break-all">
        <.lucide name="lucide-git-branch" class="size-3 shrink-0" /> {branch(@item)}
      </span>
      <span class={@item["changes"] != 0 && "text-amber-700 dark:text-amber-400"}>
        {changes(@item["changes"])}
      </span>
      <span>Last commit: {last_commit(@item)}</span>
    </p>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div :if={assigns[:computer]} class="space-y-6">
        <div class="flex flex-wrap items-start justify-between gap-4">
          <div class="min-w-0 space-y-1">
            <h1 class="text-2xl font-semibold tracking-tight break-words">{@computer.name}</h1>
            <.computer_connection connected?={@connected?} computer={@computer} />
            <div :if={@computer.state} class="text-sm text-muted-foreground">
              <.computer_rex state={@computer.state} />
              <p>
                Koba {@computer.state.version}. Last complete read: {local_time(
                  @computer.state.read_at
                )}
              </p>
            </div>
          </div>
          <div :if={@work.computers?} class="flex gap-2">
            <.button
              id="read-again"
              size="sm"
              variant="outline"
              phx-click="read"
              disabled={!@connected?}
            >
              <.lucide name="lucide-refresh-cw" class="mr-2" /> Read again
            </.button>
            <.alert_dialog id="remove-computer">
              <.alert_dialog_trigger>
                <.button size="sm" variant="outline">
                  <.lucide name="lucide-trash" class="mr-2" /> Remove
                </.button>
              </.alert_dialog_trigger>
              <.alert_dialog_content>
                <.alert_dialog_header>
                  <.alert_dialog_title>Remove {@computer.name}?</.alert_dialog_title>
                  <.alert_dialog_description>
                    Koba deletes its key and its state, and closes its connection now. The clones and
                    the files of the computer do not change. You can add it again with a new code.
                  </.alert_dialog_description>
                </.alert_dialog_header>
                <.alert_dialog_footer>
                  <.alert_dialog_cancel>Cancel</.alert_dialog_cancel>
                  <.alert_dialog_action id="remove-yes" variant="destructive" phx-click="remove">
                    Remove
                  </.alert_dialog_action>
                </.alert_dialog_footer>
              </.alert_dialog_content>
            </.alert_dialog>
          </div>
        </div>

        <.recovery recovery={@recovery} allowed?={@work.computers?} />

        <KobaWeb.ComputerStepsComponents.steps_card
          computer={@computer}
          steps={@steps}
          connected?={@connected?}
          allowed?={@work.computers?}
        />

        <.card id="clones">
          <.card_header>
            <.card_title class="text-lg">
              Clones ({if @computer.state, do: length(@computer.state.clones), else: 0})
            </.card_title>
            <.card_description :if={!@computer.state}>
              Koba has no state of this computer yet.
            </.card_description>
            <.card_description :if={@computer.state && @computer.state.clones == []}>
              The folders of its file have no clone.
            </.card_description>
          </.card_header>
          <.card_content :if={@computer.state && @computer.state.clones != []}>
            <ul class="divide-y">
              <li
                :for={clone <- @computer.state.clones}
                data-clone={clone["folder"]}
                class="space-y-3 py-4 first:pt-0 last:pb-0"
              >
                <div class="flex items-start justify-between gap-4">
                  <div class="min-w-0 space-y-1">
                    <p class="font-medium break-all">{clone["folder"]}</p>
                    <p :if={clone["repository"]} class="text-sm break-all text-muted-foreground">
                      {clone["repository"]}
                    </p>
                    <.facts item={clone} />
                  </div>
                  <.button
                    :if={@work.computers?}
                    size="icon"
                    variant="ghost"
                    phx-click="read-folder"
                    phx-value-folder={clone["folder"]}
                    disabled={!@connected?}
                    aria-label={"Read #{clone["folder"]} again"}
                  >
                    <.lucide name="lucide-refresh-cw" />
                  </.button>
                </div>
                <ul :if={clone["worktrees"] != []} class="space-y-2 border-l pl-4">
                  <li :for={worktree <- clone["worktrees"]} data-worktree={worktree["folder"]}>
                    <p class="text-sm break-all">{worktree["folder"]}</p>
                    <.facts item={worktree} />
                  </li>
                </ul>
                <p
                  :if={clone["worktrees_outside"] == nil}
                  class="text-sm text-amber-700 dark:text-amber-400"
                >
                  Worktrees not known. Git gave no answer in time or cannot read this clone, its branch
                  data has a link, Koba cannot send the name of a worktree, or the clone has more than
                  2,000 worktrees.
                </p>
                <p
                  :if={clone["worktrees_outside"] not in [nil, 0]}
                  class="text-sm text-muted-foreground"
                >
                  {plural(clone["worktrees_outside"], "worktree")} outside the folders of its file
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
