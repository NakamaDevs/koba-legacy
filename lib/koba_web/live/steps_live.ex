defmodule KobaWeb.StepsLive do
  @moduledoc """
  What an agent does in each step, for all repositories or for one, and the files of the
  repository that add to it.
  """
  use KobaWeb, :live_view

  alias Koba.{Instructions, Observer, Work.Steps}
  alias Koba.Work.{StepsList, StepsPattern}

  @impl true
  def mount(_params, _session, socket) do
    names = Observer.names() |> Enum.sort_by(&String.downcase/1)
    {:ok, assign(socket, page_title: "Steps", names: names)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    repository = if params["repo"] in socket.assigns.names, do: params["repo"], else: ""
    {:noreply, socket |> assign(repository: repository) |> load()}
  end

  @impl true
  def handle_event("select", %{"repo" => ""}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/steps")}

  def handle_event("select", %{"repo" => name}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/steps?#{[repo: name]}")}

  def handle_event(_event, _params, %{assigns: %{work: %{allowed?: false}}} = socket),
    do: {:noreply, put_flash(socket, :error, unknown(socket))}

  def handle_event("save", %{"number" => number, "text" => text} = params, socket) do
    number = String.to_integer(number)

    case Steps.save(socket.assigns.repository, number, text, params["skipped"] == "true") do
      :ok -> {:noreply, socket |> load() |> put_flash(:info, "Step #{number} is saved")}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("reset", %{"number" => number}, socket) do
    :ok = Steps.reset(socket.assigns.repository, String.to_integer(number))
    {:noreply, load(socket)}
  end

  defp load(%{assigns: %{repository: ""}} = socket),
    do: assign(socket, steps: Steps.list(), rules: nil, error: nil, note: nil, own: nil)

  defp load(%{assigns: %{repository: repository}} = socket) do
    socket = assign(socket, own: own(repository))

    case Instructions.read(repository) do
      {:ok, %{parent: parent, children: children, note: note} = instructions} ->
        steps = Steps.list(repository, List.wrap(parent) ++ children)
        rules = if note, do: nil, else: Instructions.rules(instructions)
        assign(socket, steps: steps, rules: rules, error: nil, note: note)

      {:error, message} ->
        assign(socket, steps: Steps.list(repository), rules: nil, error: message, note: nil)
    end
  end

  # The complete list of the repository from `.koba/steps.json`, or the errors of the file.
  defp own(repository) do
    case StepsList.read(repository, :all) do
      {:ok, read} -> Map.put(read, :errors, [])
      {:error, errors} -> %{list: [], pattern: nil, files: [], note: nil, errors: errors}
    end
  end

  defp kind("program"), do: "A program"
  defp kind("program_then_claude"), do: "A program, and then Claude"
  defp kind("person"), do: "A person"
  defp kind(_), do: "Claude"

  defp context(%{"from" => from, "parts" => parts}), do: "#{Enum.join(parts, ", ")} of #{from}"
  defp context(%{"file" => file}), do: "the file #{file}"
  defp context(%{"path" => path}), do: "the path #{path}"
  defp context(%{"command" => command}), do: "the output of #{command}"

  defp from(:file), do: "from the file of the repository"
  defp from(:koba), do: "text of Koba"
  defp from(:all), do: "yours, for all repositories, only in Koba"
  defp from(:repository), do: "yours, for this repository, only in Koba"

  defp own?(:repository, _), do: true
  defp own?(:all, ""), do: true
  defp own?(_, _), do: false

  defp unknown(socket),
    do:
      KobaWeb.WorkHook.refusal(
        socket.assigns.work,
        "Koba does not know you, so it changes nothing"
      )

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Instructions of the steps</h1>
        <p class="text-sm text-muted-foreground">
          An agent gets this text when it starts, and again when you send it to a step.
        </p>
        <p :if={@repository != ""} class="mt-1 text-sm text-muted-foreground">
          The files in <code>.koba/steps</code>
          of the default branch add to it, and the later text wins. The file of a part applies only to
          this part. A form here changes only the text in Koba. To change a file, push it and fetch it.
        </p>
      </div>

      <.no_work_here :if={@work.server?} />

      <form id="steps-repository" phx-change="select" class="max-w-md space-y-1 text-sm">
        <label for="steps-select" class="font-medium">Applies to</label>
        <select
          id="steps-select"
          name="repo"
          class="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
        >
          <option value="">All repositories</option>
          <option :for={name <- @names} value={name} selected={name == @repository}>{name}</option>
        </select>
      </form>

      <p
        :if={@error}
        id="steps-error"
        role="alert"
        class="rounded-md border border-destructive/50 p-3 text-sm text-destructive"
      >
        {@error} No agent and no plan starts in this repository before this is correct. The files are not on this page now.
      </p>
      <p :if={@note} id="steps-note" class="text-sm text-muted-foreground">
        {@note}, so this page cannot show its files.
      </p>

      <.card :if={@rules} id="planner-rules">
        <.card_header>
          <.card_title class="text-lg">Rules for a spec and a plan</.card_title>
          <.card_description>
            "Plan new work" uses <code>.koba/spec.md</code>
            and <code>.koba/plan.md</code>
            of the repository and of its parts. They add to the rules of Koba, and the later text wins.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <p :if={@rules == []} class="text-sm text-muted-foreground">
            This repository has no such file.
          </p>
          <div :for={file <- @rules} data-file={file.path} class="border-l-2 pl-3 text-sm">
            <code class="text-xs break-all">{file.path}</code>
            <span :if={file.part != ""} class="text-xs text-muted-foreground">
              only for {file.part}
            </span>
            <p class="break-words whitespace-pre-line text-muted-foreground">{file.text}</p>
          </div>
        </.card_content>
      </.card>

      <.card :if={@own} id="repository-steps">
        <.card_header>
          <.card_title class="text-lg">The steps of this repository</.card_title>
          <.card_description>
            The list comes from <code>.koba/steps.json</code>
            of the default branch, and from the same file in each part. A run keeps the list that it
            started with. Without the file, a repository has the 20 steps of Koba.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <ul
            :if={@own.errors != []}
            id="repository-steps-errors"
            role="alert"
            class="space-y-1 rounded-md border border-destructive/50 p-3 text-sm text-destructive"
          >
            <li :for={error <- @own.errors} class="break-words">{error}</li>
            <li class="font-medium">No agent starts in this repository before this is correct.</li>
          </ul>
          <p :if={@own.note} id="repository-steps-note" class="text-sm text-muted-foreground">
            {@own.note}, so this is the list of Koba.
          </p>
          <p :if={@own.errors == []} class="text-sm text-muted-foreground">
            Pattern: <span class="font-medium text-foreground">{@own.pattern}</span>. {length(
              @own.list
            )} steps.
            <span :for={file <- @own.files} class="block">
              <code class="break-all">{file.path}</code>
              at commit <code>{String.slice(file.commit || "not known", 0, 10)}</code>
            </span>
            <span :if={@own.files == [] and @own.note == nil}>This repository has no file.</span>
          </p>
          <ol :if={@own.list != []} id="repository-steps-list" class="divide-y text-sm">
            <li
              :for={{step, index} <- Enum.with_index(@own.list, 1)}
              id={"repository-step-#{index}"}
              data-step-name={step["name"]}
              class="space-y-1 py-2"
            >
              <p>
                <span class="font-medium tabular-nums">{index}. {step["title"]}</span>
                <code class="ml-1 text-xs">{step["name"]}</code>
                <span class="ml-1 text-xs text-muted-foreground">
                  {StepsPattern.phase_title(step["phase"])} · {kind(step["kind"])}{if step["acts"],
                    do: " · It pushes, merges, releases, or deploys"} · from {step["from"]}
                </span>
              </p>
              <p :if={step["program"]} class="text-xs text-muted-foreground">
                Program: <code class="break-all text-foreground">{step["program"]}</code>
                <span :if={step["limit"]}>, at most {step["limit"]} minutes</span>
              </p>
              <p :if={step["text_file"]} class="text-xs text-muted-foreground">
                Text: <code class="break-all">{step["text_file"]}</code>
              </p>
              <p
                :for={evidence <- StepsList.evidence(step)}
                class="text-xs text-muted-foreground"
                data-evidence={evidence.kind}
              >
                Evidence: {evidence.text}. {evidence.by} checks it. From {evidence.source}.
              </p>
              <p :for={item <- step["context"] || []} class="text-xs text-muted-foreground">
                The agent gets {context(item)}. From {item["source"]}.
              </p>
            </li>
          </ol>
          <details :if={@own.files == [] and @own.errors == []} id="repository-steps-proposal">
            <summary class="cursor-pointer text-sm font-medium">A proposal for the file</summary>
            <p class="mt-2 text-sm text-muted-foreground">
              Copy this text to <code>.koba/steps.json</code>, change it, and push it to the default
              branch. Koba does not write the file. The patterns are {Enum.join(
                StepsPattern.patterns(),
                ", "
              )}. Put the name of a step in <code>remove</code>
              to leave it out, and put a new step in <code>steps</code>
              with <code>name</code>, <code>after</code>, and <code>program</code>.
            </p>
            <pre class="mt-2 overflow-x-auto rounded-md bg-muted p-3 text-xs"><code>{StepsList.proposal()}</code></pre>
          </details>
        </.card_content>
      </.card>

      <.card id="step-instructions">
        <.card_content class="divide-y p-6">
          <details
            :for={step <- @steps}
            id={"step-#{slug(@repository)}-#{step.number}"}
            phx-mounted={JS.ignore_attributes("open")}
            class="py-3 first:pt-0 last:pb-0"
          >
            <summary class="cursor-pointer">
              <span
                data-skipped={step.skip?}
                class={["font-medium", step.skip? && "text-muted-foreground line-through"]}
              >
                {step.number}. {step.name}
              </span>
              <span class="ml-2 text-xs text-muted-foreground">
                {from(step.from)}{if step.skipped, do: ", agents skip it"}
              </span>
              <span data-base class="mt-1 block text-sm text-muted-foreground">
                {step.instructions}
              </span>
              <span
                :for={file <- step.files}
                data-file={file.path}
                class="mt-2 block border-l-2 pl-3 text-sm text-muted-foreground"
              >
                <code class="text-xs break-all text-foreground">{file.path}</code>
                <span :if={file.part != ""} class="text-xs">only for {file.part}</span>
                <span :if={file.program} data-program class="block">
                  Program: <code class="break-all text-foreground">{file.program}</code>
                </span>
                <span class="block break-words whitespace-pre-line">{file.text}</span>
              </span>
            </summary>
            <form :if={!@work.server?} phx-submit="save" class="mt-3 space-y-3">
              <input type="hidden" name="number" value={step.number} />
              <.textarea
                id={"text-#{slug(@repository)}-#{step.number}"}
                name="text"
                value={step.instructions}
                rows="4"
                aria-label={"Instructions of step #{step.number}"}
              />
              <label class="flex items-center gap-2 text-sm">
                <input type="checkbox" name="skipped" value="true" checked={step.skipped} />
                Agents skip this step
              </label>
              <div class="flex gap-2">
                <.button type="submit" size="sm">Save</.button>
                <.button
                  :if={own?(step.from, @repository)}
                  type="button"
                  variant="ghost"
                  size="sm"
                  phx-click="reset"
                  phx-value-number={step.number}
                >
                  Remove my text
                </.button>
              </div>
            </form>
          </details>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
