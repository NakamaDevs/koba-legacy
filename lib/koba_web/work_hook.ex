defmodule KobaWeb.WorkHook do
  @moduledoc """
  The agents on each page: `@work` has the active ones and the open form, and this module
  handles the events with `work-` in their name.
  """
  use KobaWeb, :verified_routes

  import Phoenix.Component, only: [assign: 2, assign: 3]
  import Phoenix.LiveView

  alias Koba.{Board, ServerMode, Work}
  alias Koba.Work.Messages

  # The page reads a terminal that it shows again each `@read_every` ms. One read costs one `rex capture`.
  @read_every 1000
  # After a key, the page reads two times: soon, and one more time later (#146).
  @after_key [150, 850]
  # A read that gave no answer in this time does not hold the next one.
  @read_limit 10_000

  def on_mount(:default, _params, session, socket) do
    if connected?(socket), do: Work.subscribe()

    allowed? =
      session["may_act"] == true && !Application.get_env(:koba, :preview_read_only, false)

    work = %{
      view: socket.view,
      local?: allowed? and session["origin"] == "local",
      media?: !ServerMode.on?() && KobaWeb.TranscriptAccess.allowed?(session["origin"]),
      allowed?: allowed?,
      # The owner of a server can change the computers there, and starts no work.
      computers?: allowed? or ServerMode.on?(),
      server?: ServerMode.on?(),
      active: Work.active(),
      asking: Work.asking(),
      # The tickets that wait in the queue.
      queue: Work.Queue.waiting(),
      start: nil,
      servers: nil,
      screens: %{},
      # The pane and the text that this page shows, for one answer. See `decide/4`.
      prompts: %{},
      # The tabs of the steps that Rex still has. See `load_tabs/2`.
      tabs: nil
    }

    {:cont,
     socket
     |> assign(work: work)
     # The timers and the reads in progress of the terminals. They change nothing on the page.
     |> put_private(:work_reads, %{timers: %{}, keys: %{}, reading: %{}})
     |> attach_hook(:work_events, :handle_event, &event/3)
     |> attach_hook(:work_info, :handle_info, &info/2)}
  end

  @doc "Why a page refuses an event. A server has one text for all of them."
  def refusal(%{server?: true}, _text), do: ServerMode.text()
  def refusal(_work, text), do: text

  @doc "Reads the servers without a wait of the page."
  def load_servers(socket) do
    page = self()

    Task.Supervisor.start_child(Koba.Work.Programs, fn ->
      send(page, {:work_servers, Work.servers()})
    end)

    socket
  end

  defp info(:work_changed, socket), do: {:halt, changed(socket)}

  defp info({:work_servers, servers}, socket), do: {:halt, put(socket, servers: servers)}

  defp info({:work_screen, id, screen, prompt}, socket) do
    work = socket.assigns.work
    prompts = if prompt, do: Map.put(work.prompts, id, prompt), else: Map.delete(work.prompts, id)

    {:halt,
     socket
     |> put(screens: Map.put(work.screens, id, screen), prompts: prompts)
     |> reads(:reading, &Map.delete(&1, id))
     |> watch(id)}
  end

  # The timed read of a terminal that the page shows. It stops when the page hides the terminal or the
  # run ends.
  defp info({:work_tick, id}, socket) do
    socket = reads(socket, :timers, &Map.delete(&1, id))

    case shown(socket, id) do
      nil -> {:halt, socket}
      run -> {:halt, socket |> read(run) |> watch(id)}
    end
  end

  defp info({:work_read, id}, socket) do
    run = shown(socket, id)
    {:halt, if(run, do: read(socket, run), else: socket)}
  end

  # An answer for an older question does not count.
  defp info({:work_tabs, ref, result}, socket) do
    case socket.assigns.work.tabs do
      %{ref: ^ref} = tabs ->
        # `:unknown` removes the buttons of the steps.
        open = with {:ok, windows} <- result, do: windows, else: (:unknown -> [])
        {:halt, put(socket, tabs: %{tabs | open: open})}

      _ ->
        {:halt, socket}
    end
  end

  defp info(_message, socket), do: {:cont, socket}

  defp changed(socket) do
    socket =
      put(socket, active: Work.active(), asking: Work.asking(), queue: Work.Queue.waiting())

    work = socket.assigns.work
    active = for {_ticket, run} <- work.active, do: run.id

    socket =
      Enum.reduce(Map.keys(socket.private.work_reads.timers) -- active, socket, &unwatch(&2, &1))

    socket =
      if work.start && busy?(work, work.start.ticket), do: put(socket, start: nil), else: socket

    socket =
      if ticket = socket.assigns[:ticket],
        do:
          socket
          |> load_runs(ticket)
          |> show_question(),
        else: socket

    cond do
      socket.view == KobaWeb.HomeLive ->
        KobaWeb.HomeLive.refresh_work(socket, true)

      socket.assigns[:last_runs] ->
        socket |> assign(:last_runs, Work.last()) |> KobaWeb.AgentsLive.places()

      true ->
        socket
    end
  end

  defp busy?(work, ticket), do: Work.of(work.active, ticket) || Work.of(work.queue, ticket)

  defp waiting?(ticket), do: Work.of(Work.Queue.waiting(), ticket) != nil

  defp event("work-" <> _, _params, %{assigns: %{work: %{allowed?: false}}} = socket),
    do:
      {:halt,
       put_flash(
         socket,
         :error,
         refusal(
           socket.assigns.work,
           "Koba does not know you, so it starts nothing. Open it on this computer, or sign in to Tailscale as a person."
         )
       )}

  defp event("work-open", %{"repository" => repository, "number" => number}, socket) do
    number = if number =~ ~r/\A\d+\z/, do: String.to_integer(number), else: number

    case Board.ticket(repository, number) do
      {:ok, ticket} ->
        if busy?(socket.assigns.work, ticket) || waiting?(ticket) do
          {:halt, changed(socket)}
        else
          start = %{
            ticket: ticket,
            form: Work.form(),
            error: nil,
            unchecked?: Work.unchecked?(ticket)
          }

          {:halt, socket |> put(start: preview(start)) |> load_servers()}
        end

      _ ->
        {:halt, put_flash(socket, :error, "Ticket not found")}
    end
  end

  # The worktree of this run is gone. The start ends the run, and the form has the words that nobody got.
  defp event("work-again", %{"id" => id}, socket) do
    run = Work.get(id)
    number = if run.number =~ ~r/\A\d+\z/, do: String.to_integer(run.number), else: run.number

    case Board.ticket(run.repository, number) do
      {:ok, ticket} ->
        kind = run.branch |> to_string() |> String.split("/") |> hd()

        form =
          Map.merge(Work.form(), %{
            "place" => run.place,
            "server" => run.server || "",
            "kind" => if(kind in Work.kinds(), do: kind, else: "feat"),
            "text" => Messages.missing(run)
          })

        start = %{
          ticket: ticket,
          form: form,
          error: nil,
          unchecked?: Work.unchecked?(ticket),
          again: run
        }

        {:halt, socket |> put(start: start) |> load_servers()}

      _ ->
        {:halt, put_flash(socket, :error, "Ticket not found")}
    end
  end

  defp event("work-change", %{"start" => form}, %{assigns: %{work: %{start: %{}}}} = socket) do
    start = socket.assigns.work.start
    next = %{start | form: merge(start.form, form), error: nil}
    place = &Map.take(&1.form, ~w(place server))
    {:halt, put(socket, start: if(place.(next) == place.(start), do: next, else: preview(next)))}
  end

  defp event("work-close", _params, socket), do: {:halt, put(socket, start: nil)}

  defp event(
         "work-start",
         %{"start" => form, "queue" => "true"},
         %{assigns: %{work: %{start: %{}}}} = socket
       ) do
    start = socket.assigns.work.start
    form = merge(start.form, form)

    case Work.Queue.add(start.ticket, form) do
      {:ok, _line} ->
        text = "The ticket is in the queue. See the page Agents"
        {:halt, socket |> put(start: nil) |> changed() |> put_flash(:info, text)}

      {:error, message} ->
        {:halt, put(socket, start: %{start | form: form, error: message})}
    end
  end

  defp event("work-start", %{"start" => form}, %{assigns: %{work: %{start: %{}}}} = socket) do
    start = socket.assigns.work.start

    result =
      cond do
        start[:again] -> Work.start_again(start.again, start.ticket, merge(start.form, form))
        waiting?(start.ticket) -> {:error, "This ticket is in the queue."}
        true -> Work.start_steps(start.ticket, merge(start.form, form))
      end

    case result do
      {:ok, _run} when socket.view == KobaWeb.HomeLive ->
        {:halt,
         socket
         |> put(start: nil)
         |> changed()
         |> put_flash(:info, "Koba started work on the ticket.")}

      {:ok, run} ->
        {:halt,
         socket
         |> put(start: nil)
         |> put_flash(:info, "Koba starts the steps in #{run.folder}")
         |> push_navigate(to: "/tickets/#{run.repository}/#{run.number}")}

      {:error, message} ->
        form = merge(start.form, form)
        {:halt, put(socket, start: %{start | form: form, error: message})}
    end
  end

  # The page shows below the text field if the agent has the words, so no text here says it too early.
  defp event("work-say", %{"run" => id} = params, socket) do
    words? = String.trim(params["text"] || "") != ""

    options = [interrupt: params["interrupt"] == "true"]

    case Work.say(Work.get(id), params["step"], params["text"], options) do
      :ok when words? ->
        {:halt, socket |> clear_flash(:error) |> clear_flash(:info) |> changed()}

      :ok ->
        {:halt, socket |> clear_flash(:error) |> changed() |> put_flash(:info, "Koba goes on")}

      error ->
        {:halt, socket |> clear_flash(:info) |> changed() |> error(error)}
    end
  end

  # The button that had the focus goes away or turns off, so the server says where the focus goes.
  defp event("work-answer", %{"question" => id, "answer" => answer} = params, socket) do
    case Work.answer(id, answer) do
      :ok ->
        # The callout goes away in this same change. A later one moves the card, and the browser
        # then drops the focus.
        {:halt, socket |> clear_flash(:error) |> changed() |> focus_next()}

      {:ok, :selected} ->
        {:halt, socket |> clear_flash(:error) |> focus(params["button"] || "decision")}

      error ->
        # The question can be gone, because another page was first.
        {:halt, socket |> changed() |> error(error) |> focus(params["button"] || "decision")}
    end
  end

  defp event("work-change-answer", %{"question" => id}, socket) do
    result = Work.change_answer(id)
    socket = if result == :ok, do: clear_flash(socket, :error), else: error(socket, result)
    {:halt, changed(socket)}
  end

  defp event("work-accept", %{"id" => id}, socket) do
    result = Work.accept(Work.get(id))
    socket = if result == :ok, do: clear_flash(socket, :error), else: error(socket, result)
    {:halt, socket |> changed() |> focus_next()}
  end

  # Only what a question in a terminal needs.
  defp event("work-key", %{"id" => id, "key" => key} = params, socket)
       when key in ~w(1 2 3 4 up down enter escape) do
    {result, socket} = decide(socket, id, params["prompt"], &Work.key(&1, key))
    socket = if result == :ok, do: read_after_key(socket, id), else: socket
    {:halt, error(socket, result)}
  end

  defp event("work-trust", %{"id" => id} = params, socket) do
    {result, socket} = decide(socket, id, params["prompt"], &Work.trust/1)

    socket =
      if result == :ok,
        do: socket |> put(screens: Map.delete(socket.assigns.work.screens, id)) |> unwatch(id),
        else: socket

    done(socket, result, "The agent starts")
  end

  # Koba looks again at one destination of the release of a ticket, and at no other one (#142).
  defp event(
         "work-target-again",
         %{"repository" => repository, "number" => number, "target" => target},
         socket
       ) do
    socket =
      case Koba.Delivery.Targets.again(repository, number, target) do
        {:ok, look} ->
          put_flash(
            socket,
            :info,
            "Koba looked at #{target} again: #{Koba.Delivery.Check.text(look.state)}. #{look.text}"
          )

        {:error, text} ->
          put_flash(socket, :error, text)
      end

    {:halt, changed(socket)}
  end

  defp event("work-screen", %{"id" => id}, socket), do: {:halt, read(socket, Work.get(id))}

  defp event("work-hide", %{"id" => id}, socket),
    do:
      {:halt,
       socket
       |> put(
         screens: Map.delete(socket.assigns.work.screens, id),
         prompts: Map.delete(socket.assigns.work.prompts, id)
       )
       |> unwatch(id)}

  defp event("work-show", %{"id" => id} = params, socket) do
    case Work.get(id) do
      %{mode: "steps"} = run -> show_tab(socket, run, params["step"])
      run -> done(socket, Work.Rex.show(run), "The Rex app shows the session")
    end
  end

  defp event("work-stop", %{"id" => id}, socket),
    do: done(socket, Work.stop(Work.get(id)), "The agent stopped. Its worktree is still there.")

  # A pause never waits for the end of a step. See `docs/specs/k87-pause-and-update.md`.
  defp event("work-pause", %{"id" => id}, socket) do
    case Work.Pause.pause(Work.get(id)) do
      {:ok, %{pause: "paused"}} ->
        {:halt, socket |> changed() |> put_flash(:info, "The agent is paused.")}

      {:ok, _run} ->
        {:halt, socket |> changed() |> put_flash(:info, "Koba ends the programs of this step.")}

      error ->
        {:halt, socket |> changed() |> error(error)}
    end
  end

  defp event("work-continue", %{"run" => id} = params, socket),
    do: finished(socket, Work.Pause.continue(Work.get(id), params["text"]), "The agent goes on.")

  # The run waits for a correction of the review of the runs. See `Koba.RunsReview.Hold`.
  defp event("work-continue-held", %{"id" => id}, socket) do
    result = Koba.RunsReview.Hold.continue(Work.get(id))
    finished(socket, result, "The run goes on without the correction.")
  end

  defp event("work-pause-all", _params, socket) do
    results = Work.Pause.pause_all()
    refused = for {run, {:error, text}} <- results, do: "#{run.repository}##{run.number}: #{text}"
    text = "Koba paused the queue and #{length(results) - length(refused)} agents."

    socket = socket |> changed() |> put_flash(:info, text)

    {:halt,
     if(refused == [], do: socket, else: put_flash(socket, :error, Enum.join(refused, " ")))}
  end

  defp event("work-continue-all", _params, socket) do
    results = Work.Pause.continue_all()
    {:halt, socket |> changed() |> put_flash(:info, "Koba continued #{length(results)} agents.")}
  end

  defp event("work-aside", %{"repository" => repository, "number" => number} = params, socket) do
    result = Work.Aside.set_aside(repository, number, params["why"])
    finished(socket, result, "The ticket is set aside. The next ticket can start.")
  end

  defp event("work-back", %{"repository" => repository, "number" => number}, socket) do
    result = Work.Aside.bring_back(repository, number)
    finished(socket, result, "The ticket is back, at the first place of today.")
  end

  defp event("work-reverse", %{"decision" => id} = params, socket) do
    result = with {id, ""} <- Integer.parse(id), do: Work.reverse(id, params["text"])
    result = if result == :error, do: {:error, "Koba does not know this decision"}, else: result
    finished(socket, result, "The decision is reversed. Koba does the step again.")
  end

  defp event("work-tab-show", %{"id" => id, "name" => name}, socket) do
    run = Work.get(id)

    case Enum.find(run.tabs || [], &(&1["name"] == name and &1["kind"] == "rex")) do
      nil ->
        {:halt, put_flash(socket, :error, "This tab is not in Rex.")}

      tab ->
        result = Work.Rex.show(%{run | session: tab["session"] || run.session}, tab["id"])
        result = if result == :closed, do: {:error, "The tab #{name} is closed."}, else: result
        done(socket, result, "The Rex app shows #{name}")
    end
  end

  defp event("work-tab-stop", %{"id" => id, "name" => name}, socket),
    do: finished(socket, Work.Tabs.stop(Work.get(id), name), "The tab #{name} stopped.")

  defp event("work-tabs-close", %{"id" => id}, socket),
    do: finished(socket, Work.close_tabs(Work.get(id)), "Koba closed the tabs of this ticket.")

  defp event("work-update", params, socket) do
    version = if params["version"] in [nil, ""], do: nil, else: params["version"]

    case Koba.LocalUpdate.start(version, params["confirm"] == "true") do
      {:ok, state} ->
        text =
          "Koba builds #{state["wanted"] || "the newest release"} now. It goes on in this time."

        {:halt, put_flash(socket, :info, text)}

      {:done, state} ->
        {:halt, put_flash(socket, :info, "Koba #{state["works_now"]} works already.")}

      {:error, text} ->
        {:halt, put_flash(socket, :error, text)}
    end
  end

  defp event("work-push", %{"id" => id, "allow" => allow}, socket) do
    :ok = Work.allow_push(Work.get(id), allow == "true")
    {:halt, socket}
  end

  defp event(_name, _params, socket), do: {:cont, socket}

  @doc "The agents of the ticket on the page, and the steps of the newest one."
  def load_runs(socket, ticket) do
    runs = Work.runs(ticket.repository, ticket.number)

    socket
    |> assign(
      runs: runs,
      story: Work.Story.read(List.first(runs)),
      messages: if(runs == [], do: [], else: Messages.list(hd(runs)))
    )
    |> load_tabs(false)
    |> refresh_ticket()
  end

  # The list refreshes its timeline once after it applies the new filters.
  defp refresh_ticket(socket) do
    if socket.view == KobaWeb.HomeLive, do: socket, else: KobaWeb.Timeline.refresh(socket)
  end

  # Koba finds the try at the click, because the page can be old. Without a step, it is the newest
  # try of the run.
  defp show_tab(socket, run, step) do
    attempts = Work.Attempts.list(run)
    socket = socket |> clear_flash(:info) |> clear_flash(:error)

    with {:ok, number} <- number(step),
         %{} = attempt <- Work.Attempts.tab(attempts, number) do
      result = Work.Rex.show(run, attempt.block)
      socket = load_tabs(socket, true)
      name = Work.Attempts.label(attempts, attempt)

      case result do
        :ok ->
          {:halt, put_flash(socket, :info, "The Rex app shows #{name}")}

        :closed ->
          text = "The tab #{name} is closed. The Rex app shows the session of the ticket."
          socket = socket |> close_tab(attempt.block) |> put_flash(:info, text)
          # The button of the step goes away, and it had the focus.
          {:halt, if(number, do: focus(socket, "open-in-rex"), else: socket)}

        error ->
          {:halt, error(socket, error)}
      end
    else
      _ -> {:halt, put_flash(socket, :error, "This step has no tab in Rex.")}
    end
  end

  defp number(nil), do: {:ok, nil}

  defp number(step) do
    if is_binary(step) and step =~ ~r/\A\d{1,2}\z/,
      do: {:ok, String.to_integer(step)},
      else: :error
  end

  # Rex can still have the tab, when only the other half of a split tab is open.
  defp close_tab(%{assigns: %{work: %{tabs: %{} = tabs}}} = socket, block),
    do: put(socket, tabs: %{tabs | closed: [block | tabs.closed]})

  defp close_tab(socket, _block), do: socket

  # Asks Rex which tabs are open, without a wait of the page. The same tabs cause no second question,
  # also after an error, because each event of an agent comes here.
  defp load_tabs(socket, again?) do
    %{work: work, runs: runs, story: story} = Map.merge(%{runs: [], story: nil}, socket.assigns)
    run = List.first(runs)
    key = if connected?(socket) and work.allowed?, do: tabs_key(run, story)

    cond do
      key == nil ->
        put(socket, tabs: nil)

      match?(%{key: ^key}, work.tabs) and not again? ->
        socket

      true ->
        {page, ref} = {self(), make_ref()}

        Task.Supervisor.start_child(Koba.Work.Programs, fn ->
          send(page, {:work_tabs, ref, Work.Rex.open_tabs(run)})
        end)

        # The last answer stays until the new one comes, but only for the same session.
        {id, session, _, _} = key

        old =
          case work.tabs do
            %{key: {^id, ^session, _, _}} = tabs -> tabs
            _ -> %{open: [], closed: []}
          end

        put(socket, tabs: %{key: key, ref: ref, open: old.open, closed: old.closed})
    end
  end

  defp tabs_key(%{place: "rex", session: "" <> session} = run, %{tab: {_, _}} = story) do
    windows = for %{tab: {_, attempt}} <- story.steps, do: attempt.window
    {run.id, session, windows, run.finished_at != nil}
  end

  defp tabs_key(_run, _story), do: nil

  # In a run with steps, each answer counts at once, and another question can stay.
  defp focus_next(socket) do
    open? = match?(%{questions: [_ | _]}, socket.assigns[:story])
    focus(socket, if(open?, do: "decision", else: "agent-state"))
  end

  @doc "Shows the terminal when it has a question."
  def show_question(socket) do
    with [%{place: "rex", state: "asks"} = run | _] <- socket.assigns.runs,
         true <- connected?(socket) and socket.assigns.work.allowed?,
         false <- is_map_key(socket.assigns.work.screens, run.id) do
      read(socket, run)
    else
      _ -> socket
    end
  end

  # An answer is only for the pane and the text that the page showed, and it counts one time. A page with
  # an older question gets the new text, and sends nothing.
  defp decide(socket, id, shown, act) do
    {prompt, prompts} = Map.pop(socket.assigns.work.prompts, id)
    socket = put(socket, prompts: prompts)
    run = Work.get(id)

    with %{id: prompt_id, pane: pane} <- prompt,
         true <- shown in [nil, prompt_id],
         true <- run.finished_at == nil and pane(run) == pane,
         :ok <- Work.RexScope.check(run),
         {:ok, text} <- Work.Rex.screen(run),
         true <- prompt_id(pane, text) == prompt_id do
      {act.(run), socket}
    else
      {:error, _} = error ->
        {error, socket}

      _ ->
        socket = if run && run.finished_at == nil, do: read(socket, run), else: socket
        {{:error, "The terminal question changed. Read it again before you answer."}, socket}
    end
  end

  # The session, the pane and the attempt, or nil when the open attempt has no confirmed pane.
  defp pane(%{place: "rex", session: "" <> session, block: "" <> block} = run) do
    attempt = if run.mode == "steps", do: run |> Work.Attempts.list() |> Work.Attempts.open()

    if attempt == nil or attempt.block == block,
      do: {session, block, attempt && attempt.id}
  end

  defp pane(_run), do: nil

  defp prompt_id(pane, text),
    do: :crypto.hash(:sha256, :erlang.term_to_binary({pane, text})) |> Base.encode16(case: :lower)

  # Starts one read of the terminal. While a read is in progress, it starts no second one.
  defp read(socket, nil), do: socket

  defp read(socket, run) do
    now = System.monotonic_time(:millisecond)

    case socket.private.work_reads.reading[run.id] do
      started when is_integer(started) and now - started < @read_limit ->
        socket

      _ ->
        screen(run)
        reads(socket, :reading, &Map.put(&1, run.id, now))
    end
  end

  # The run of a terminal that the page shows, or nil when the terminal is hidden or the run ended.
  defp shown(socket, id) do
    with true <- is_map_key(socket.assigns.work.screens, id),
         %{place: "rex", finished_at: nil} = run <- Work.get(id) do
      run
    else
      _ -> nil
    end
  end

  # One timer for each terminal that this page shows. A page that is not connected, a page that cannot
  # act and a server start none.
  defp watch(socket, id) do
    work = socket.assigns.work

    if connected?(socket) and work.allowed? and not work.server? and
         not is_map_key(socket.private.work_reads.timers, id) and shown(socket, id) != nil do
      timer = Process.send_after(self(), {:work_tick, id}, @read_every)
      reads(socket, :timers, &Map.put(&1, id, timer))
    else
      socket
    end
  end

  defp unwatch(socket, id) do
    %{timers: timers, keys: keys} = socket.private.work_reads
    Enum.each(List.wrap(timers[id]) ++ Map.get(keys, id, []), &Process.cancel_timer/1)

    socket
    |> reads(:timers, &Map.delete(&1, id))
    |> reads(:keys, &Map.delete(&1, id))
  end

  # The reads after a key replace the reads of the key before it.
  defp read_after_key(socket, id) do
    Enum.each(Map.get(socket.private.work_reads.keys, id, []), &Process.cancel_timer/1)
    timers = for wait <- @after_key, do: Process.send_after(self(), {:work_read, id}, wait)
    reads(socket, :keys, &Map.put(&1, id, timers))
  end

  defp reads(socket, key, change),
    do: put_private(socket, :work_reads, Map.update!(socket.private.work_reads, key, change))

  defp screen(run) do
    page = self()

    Task.Supervisor.start_child(Koba.Work.Programs, fn ->
      run = Work.get(run.id)
      pane = pane(run)

      {text, prompt} =
        case pane && Work.Rex.screen(run) do
          nil -> {"Koba has no confirmed pane for this step. Inspect Rex.", nil}
          {:ok, text} -> {text, %{id: prompt_id(pane, text), pane: pane}}
          {:error, message} -> {message, nil}
        end

      send(page, {:work_screen, run.id, text, prompt})
    end)
  end

  defp focus(socket, id), do: push_event(socket, "focus-on", %{id: id})

  # The same as `done/3`, for an action that changes what the page shows.
  defp finished(socket, result, text) do
    socket = socket |> clear_flash(:error) |> changed()

    case result do
      :ok -> {:halt, put_flash(socket, :info, text)}
      {:ok, _} -> {:halt, put_flash(socket, :info, text)}
      error -> {:halt, error(socket, error)}
    end
  end

  defp done(socket, :ok, text), do: {:halt, put_flash(socket, :info, text)}
  defp done(socket, error, _text), do: {:halt, error(socket, error)}

  defp error(socket, {:error, message}), do: put_flash(socket, :error, message)
  defp error(socket, _), do: socket

  defp put(socket, changes),
    do: assign(socket, :work, Map.merge(socket.assigns.work, Map.new(changes)))

  # Only Koba gives the identity of the workspace. The browser cannot replace it.
  defp merge(saved, form), do: Map.merge(saved, Map.delete(form, "workspace"))

  # The workspace and the clone that the person sees. A change after this holds the start (K71).
  defp preview(start) do
    {seen, error} =
      case Work.preview(start.ticket, start.form) do
        {:ok, seen} -> {seen, nil}
        {:error, reason} -> {nil, reason}
      end

    %{start | form: Map.put(start.form, "workspace", seen), error: error}
  end
end
