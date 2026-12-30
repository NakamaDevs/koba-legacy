defmodule Koba.Work.Server do
  @moduledoc """
  Starts the agents and follows them. A headless agent is a program of this process. An agent
  on Rex goes on without Koba.

  In an outage of the database, this process stays, keeps its state, and tries again later. See
  `docs/specs/k46-stay-up-on-a-busy-computer.md`.
  """
  use GenServer

  require Logger

  import Ecto.Query, only: [from: 2]

  alias Koba.{Board, Command, Database, Repo, Work}
  alias Koba.Tasks.Lanes

  alias Koba.Work.{
    Attempts,
    Events,
    Evidence,
    Heavy,
    Messages,
    Permission,
    Question,
    Questions,
    Queue,
    Rex,
    RexScope,
    Run,
    Runner,
    Worktree
  }

  @tasks Koba.Work.Programs
  @tick :timer.seconds(3)
  @places_limit :timer.seconds(30)
  @end_of_program :timer.seconds(15)
  # Each question to a Rex server starts a program, so it is not in each tick.
  @slow 5
  # Seconds without a word of a new agent in a terminal.
  @quiet Application.compile_env(:koba, :work_quiet, 8)
  # A look for closed tickets reads the lists of the trackers, so it is about one time in a minute.
  @closed 20
  # A turn of a headless agent, in seconds.
  @limit 4 * 60 * 60
  @busy "Koba is very busy and did not answer. Look at the page again in a minute."

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc "Starts the program of a new run. A run with steps can start at a later step."
  def launch(run, step \\ nil) do
    # Without an answer in time, this process still starts the run later.
    ask({:launch, run, step}, :ok)
  end

  @doc "Gives a run with steps the words of the owner, or sends it to a step, or both."
  def guide(run, step, text),
    do: ask({:guide, run.id, step, text})

  @doc "Sends a message. `words` are the ones of the owner, for the questions that it closes."
  def say(run, message, words),
    do: ask({:say, run.id, message, words})

  @doc "Gives an answer to a question. This process does it, so a second click finds the first one."
  def answer(question_id, answer),
    do: ask({:answer, question_id, answer})

  @doc "Opens an answered question about a control file again, and stops what came after the answer."
  def change_answer(question_id), do: ask({:change_answer, question_id})

  @doc """
  The same for an answer from the API. This process checks what the API can answer, directly before it
  saves the answer. An error has its code.
  """
  def answer_from_api(question_id, answer),
    do: ask({:answer_from_api, question_id, answer}, {:error, "unavailable", @busy})

  @doc """
  Sends a message of a program, or sends the run to a step. This process checks directly before it that no
  question is open, and that a program can start the ticket. See `docs/specs/k84-act-through-mcp.md`.
  """
  def say_from_api(run_id, step, text),
    do: ask({:say_from_api, run_id, step, text}, {:error, "unavailable", @busy})

  @doc "Sends a key to the terminal of an agent on Rex."
  def key(%Run{place: "rex", block: "" <> _} = run, key) do
    with :ok <- RexScope.check(run), do: Rex.send_key(run, key)
  end

  def key(_run, _key), do: {:error, "This agent has no terminal"}

  @doc "Looks now which of the steps that wait can start."
  def places, do: GenServer.cast(__MODULE__, :places)

  @doc "Looks now which runs have a closed ticket, after a read of the tracker."
  def closed_tickets, do: GenServer.cast(__MODULE__, :closed)

  @doc "Reads the new lines of an agent now. A hook of the agent asks for this."
  def news(id), do: GenServer.cast(__MODULE__, {:news, id})

  @doc "A headless attempt does not end. This process has the one that waits for its program."
  def stuck(run, attempt, reason),
    do: GenServer.cast(__MODULE__, {:stuck, run, attempt.id, reason})

  @doc "Ends the program. The worktree and the conversation stay."
  def stop(run), do: ask({:stop, run.id})

  @doc "Ends the programs of a run that pauses, without a wait of the caller. See `Koba.Work.Pause`."
  def pause(id), do: GenServer.cast(__MODULE__, {:pause, id})

  @doc "A paused run goes on in its step, with the words of the owner when there are some."
  def continue(id, text), do: GenServer.cast(__MODULE__, {:continue, id, text})

  # The process can be busy, or the keeper starts it again now.
  defp ask(message, late \\ {:error, @busy}) do
    GenServer.call(__MODULE__, message, 45_000)
  catch
    :exit, {reason, _} when reason in [:timeout, :noproc] -> late
  end

  # The work of the start is a part of the start, so a run that comes after it starts one time. In an outage
  # this gives no error, because a failed start would come again and again. The first message tries again.
  @impl true
  def init(options) do
    # Rex can be slow, and the start does not wait for it.
    Task.Supervisor.start_child(@tasks, &Koba.Model.recover/0)

    state = %{
      tick: Keyword.get(options, :tick, @tick),
      # If the work of the start is done, see `prepare/2`.
      started?: false,
      # The time until the next try after an outage.
      wait: Database.first(),
      count: 0,
      programs: %{},
      # The processes that take a run with steps to its next step: the ID, the step, and the start.
      runners: %{},
      # The runs that had a place while their process still ended its turn (#115).
      missed: MapSet.new(),
      # The supervisor owns recovery, not the request that triggered the step.
      recovering: %{},
      reads: MapSet.new(),
      again: MapSet.new(),
      # One worker checks the queue. A change during the check needs one more look.
      check_places: Keyword.get(options, :check_places, fn -> Queue.ready() ++ Heavy.ready() end),
      retry_places_ms: Keyword.get(options, :retry_places_ms, 1_000),
      probe: nil,
      probe_timer: nil,
      refresh?: false,
      retry: nil
    }

    if state.tick, do: Process.send_after(self(), :tick, state.tick)

    case prepare(state) do
      {:ok, state} ->
        {:ok, calm(state)}

      {:outage, state} ->
        Database.answers(false)
        later(state, :start)
        {:ok, state}
    end
  end

  # Each message comes here first, so nothing starts before the old runs are clear. A run that starts with
  # this message (`new`) is not an old one.
  defp prepare(state, new \\ nil)
  defp prepare(%{started?: true} = state, _new), do: {:ok, state}

  defp prepare(state, new) do
    began = System.monotonic_time(:millisecond)

    result =
      Database.attempt(fn ->
        # The headless programs ended with the last Koba.
        from(r in Run,
          where: is_nil(r.finished_at) and r.place == "headless" and r.mode == "single",
          where: r.id != ^(new || Ecto.UUID.generate())
        )
        |> Repo.update_all(set: [state: "interrupted", finished_at: DateTime.utc_now(:second)])

        # A Rex start can have succeeded before its ID was saved. Do not start it again.
        from(r in Run,
          where: is_nil(r.finished_at) and r.place == "rex" and r.mode == "single",
          where: is_nil(r.session) and r.state in ["pending", "starting"],
          where: r.id != ^(new || Ecto.UUID.generate())
        )
        |> Repo.update_all(
          set: [
            state: "asks",
            message: "The Rex session status is unknown. Inspect Rex before you start again."
          ]
        )

        Koba.Planner.recover()
        Repo.all(from(r in Run, where: is_nil(r.finished_at) and r.mode == "steps"))
      end)

    with {:ok, runs} <- result do
      state = %{state | started?: true}
      old = Enum.reject(runs, &(&1.id == new))
      state = Enum.reduce(old, state, &runner(&2, &1, nil, fn -> Runner.resume(&1) end))
      # The time until each old run has its process again. See `Koba.Service`.
      Koba.Service.reconciled(System.monotonic_time(:millisecond) - began, length(old))
      {:ok, state}
    else
      {:error, :outage} -> {:outage, state}
    end
  end

  # Gives what `work` gives, or `{:outage, state}` with the state before the message.
  defp safely(state, message, work) do
    new = with {:launch, run, _step} <- message, do: run.id, else: (_ -> nil)

    with {:ok, state} <- prepare(state, new) do
      case Database.attempt(fn -> work.(state) end) do
        {:ok, result} -> result
        {:error, :outage} -> {:outage, state}
      end
    end
  end

  @impl true
  def handle_call(message, from, state) do
    with {:outage, state} <- safely(state, message, &call(message, from, &1)) do
      case message do
        # The run is in the database already, so its start only waits.
        {:launch, _, _} ->
          later(state, message)
          {:reply, :ok, state}

        {:answer_from_api, _, _} ->
          {:reply, {:error, "unavailable", Database.text()}, state}

        {:say_from_api, _, _, _} ->
          {:reply, {:error, "unavailable", Database.text()}, state}

        _ ->
          {:reply, {:error, Database.text()}, state}
      end
    end
  end

  # The next look finds the same lines and the same stuck attempt, so nothing must wait here.
  @impl true
  def handle_cast(message, state) do
    with {:outage, state} <- safely(state, message, &cast(message, &1)), do: {:noreply, state}
  end

  @impl true
  def handle_info({ref, result}, %{probe: %{ref: ref}} = state) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    state = stop_probe(state)

    case result do
      {:ok, ids} ->
        # A separate message lets the usual outage handler retry the database read.
        send(self(), {:places, Enum.uniq(ids)})
        state = %{state | retry: nil}
        {:noreply, if(state.refresh?, do: places(state), else: state)}

      {:error, :outage} ->
        {:noreply, retry_probe(state, :database)}
    end
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{probe: %{ref: ref}} = state),
    do: {:noreply, state |> stop_probe() |> retry_probe(:crash)}

  def handle_info({:places_timeout, ref}, %{probe: %{ref: ref}} = state) do
    Task.shutdown(state.probe, :brutal_kill)
    {:noreply, state |> stop_probe() |> retry_probe(:timeout)}
  end

  def handle_info({:retry_places, token}, %{retry: token} = state) when is_reference(token),
    do: {:noreply, places(%{state | retry: :running})}

  # A reply or a timer can arrive after the worker has ended.
  def handle_info({ref, _}, state) when is_reference(ref), do: {:noreply, state}

  def handle_info({kind, _}, state) when kind in [:places_timeout, :retry_places],
    do: {:noreply, state}

  def handle_info(message, state) do
    with {:outage, state} <- safely(state, message, &info(message, &1)) do
      Database.answers(false)
      later(state, message)
      # Only one kind of message makes the time longer, because many can come in one outage.
      wait = if message in [:tick, :start], do: Database.longer(state.wait), else: state.wait
      {:noreply, %{state | wait: wait}}
    end
  end

  defp later(state, message), do: Process.send_after(self(), message, state.wait)

  defp call({:launch, %{mode: "steps"} = run, step}, _from, state),
    do: {:reply, :ok, runner(state, run, step, fn -> Runner.go(run, step: step) end)}

  defp call({:launch, %{place: "rex"} = run, _step}, _from, state) do
    {count, _} =
      Repo.update_all(
        from(r in Run, where: r.id == ^run.id and r.state == "pending" and is_nil(r.finished_at)),
        set: [state: "starting"]
      )

    if count == 1,
      do: {:reply, :ok, program(state, Work.get(run.id), "", [])},
      else: {:reply, :ok, state}
  end

  defp call({:launch, run, _step}, _from, state),
    do: {:reply, :ok, program(state, run, "", [])}

  defp call({:guide, id, step, text}, _from, state) do
    run = Work.get(id)
    questions = Questions.open(run)
    attempts = Attempts.list(run)
    open = Attempts.open(attempts)
    koba = Enum.find(questions, &(&1.position == 9))
    gone = if open == nil or step != nil, do: Worktree.refusal(run)

    cond do
      gone ->
        {:reply, {:error, gone}, state}

      step ->
        state = kill_runners(state, run)

        with :ok <- Runner.halt(run), {:ok, run} <- reopen(run) do
          Attempts.go_back(run, step)
          run = guided(run, questions, text)
          {:reply, :ok, runner(state, run, step, fn -> Runner.go(run, step: step) end)}
        else
          error -> {:reply, error, state}
        end

      text != nil and koba != nil ->
        answered(state, koba, text)

      open != nil ->
        {:reply, {:error, "The agent works now. Stop it, or wait for its answer."}, state}

      run.finished_at == nil and text == nil ->
        {:reply, {:error, "Write a message, or select a step"}, state}

      run.state == "waits" and run.step == 20 and questions == [] ->
        {:reply, {:error, "All steps are done. Select the step that Koba does again."}, state}

      true ->
        case reopen(run) do
          {:ok, run} ->
            run = guided(run, questions, text)
            last = List.last(attempts)
            step = if last && last.state in ~w(stopped failed), do: last.step
            {:reply, :ok, runner(state, run, step, fn -> Runner.go(run, step: step) end)}

          error ->
            {:reply, error, state}
        end
    end
  end

  defp call({:say, id, message, words}, _from, state) do
    run = Work.get(id)
    questions = Questions.open(run)

    done = fn -> Questions.close(questions, "message", words) end

    if gone = Worktree.refusal(run),
      do: {:reply, {:error, gone}, state},
      else: deliver(state, Work.get(id), message, questions, done)
  end

  defp call({:answer, id, answer}, _from, state) do
    question = Questions.get(id)
    run = question && Work.get(question.run_id)

    cond do
      question == nil ->
        {:reply, {:error, "Koba does not know this question"}, state}

      question.state == "answered" ->
        {:reply, {:error, "This question already has an answer: #{question.answer}"}, state}

      question.state == "closed" ->
        {:reply, {:error, "This question is closed"}, state}

      # "Stop" needs no worktree.
      gone = answer != "Stop" && Worktree.refusal(run) ->
        {:reply, {:error, gone}, state}

      run.mode == "steps" ->
        answered(state, question, answer)

      run.state in ~w(starting working) ->
        {:reply, {:error, "The agent works now. Answer when it stops."}, state}

      true ->
        answers =
          for other <- Questions.open(run),
              do: {other, if(other.id == id, do: answer, else: other.selected)}

        if Enum.all?(answers, &elem(&1, 1)),
          do: send_answers(state, run, answers),
          else: select(state, question, answer)
    end
  end

  defp call({:answer_from_api, id, answer}, _from, state) do
    question = Questions.get(id)

    cond do
      question == nil ->
        {:reply, {:error, "unknown_question", "Koba does not know this question."}, state}

      question.state != "open" ->
        {:reply, {:error, "closed", "This question is closed, or it has an answer."}, state}

      not Permission.answer?(question) ->
        text = "Only the owner can answer this question, on the page of the ticket."
        {:reply, {:error, "only_page", text}, state}

      # Other words would go to all later sessions as the words of the owner.
      Evidence.koba?(question) and answer not in Question.names(question) ->
        text = "For this question, the answer must be the name of one of its answers."
        {:reply, {:error, "wrong_answer", text}, state}

      # The look saves what it finds, so an answer that Koba refuses does not come here.
      gone = answer != "Stop" && Worktree.refusal(Work.get(question.run_id)) ->
        {:reply, {:error, "no_worktree", gone}, state}

      true ->
        answered(state, question, answer, "api")
    end
  end

  defp call({:say_from_api, id, step, text}, from, state) do
    run = Work.get(id)

    cond do
      run.mode != "steps" or Questions.open(run) != [] ->
        text = "The run has a question, or it has no steps. Answer it first, or use the page."
        {:reply, {:error, "only_page", text}, state}

      not Permission.start?(run) ->
        text = "The last run of this ticket needs a decision of the owner, on the page."
        {:reply, {:error, "only_page", text}, state}

      true ->
        # The later sessions must not read it as the words of the owner.
        text = text && "From the API: " <> String.trim(text)

        with :ok <- RexScope.check(run),
             {:reply, :ok, state} <- call({:guide, id, step, text}, from, state) do
          {:reply, :ok, state}
        else
          {:reply, {:error, text}, state} -> {:reply, {:error, "not_done", text}, state}
          {:error, text} -> {:reply, {:error, "not_done", text}, state}
        end
    end
  end

  defp call({:change_answer, id}, _from, state) do
    question = Questions.get(id)
    run = question && Work.get(question.run_id)

    cond do
      question == nil or run == nil ->
        {:reply, {:error, "Koba does not know this question"}, state}

      run.finished_at != nil or not Runner.can_change?(question, Attempts.list(run)) ->
        {:reply, {:error, "This answer cannot change any more. The run went on with it."}, state}

      true ->
        state = kill_runners(state, run)

        with :ok <- Runner.halt(run) do
          Runner.change_answer(Work.get(run.id), question)
          Work.broadcast()
          {:reply, :ok, state}
        else
          error -> {:reply, error, state}
        end
    end
  end

  defp call({:stop, id}, _from, state) do
    run = Work.get(id)

    case RexScope.check(run) do
      :ok ->
        if run.mode == "steps", do: stop_steps(state, run), else: stop_single(state, run)

      error ->
        {:reply, error, state}
    end
  end

  # All or nothing: a stop of Koba must not close the questions and lose the next step.
  defp guided(run, questions, text) do
    {:ok, run} =
      Repo.transaction(fn ->
        Questions.close(questions, "message", text)
        run |> Runner.words(text || "") |> Work.update(state: "starting", message: nil)
      end)

    Work.broadcast()
    run
  end

  # Another question can still wait, so the runner decides if the next step starts.
  defp answered(state, question, answer, by \\ "answer") do
    run = Work.get(question.run_id)

    # All or nothing: after an outage in the middle, a second click would find a question that is answered,
    # and nothing would go on.
    {:ok, result} =
      Repo.transaction(fn ->
        result = Runner.answer(question, answer, by)
        if result == :stop, do: finish(run, "stopped")

        # A stop of Koba can come before the next step starts. Then `Runner.resume/1` finds this state.
        if result == :go and run.finished_at == nil and
             (by == "api" or not still_waits?(run, question)),
           do: goes_on(run)

        result
      end)

    # The answer can come from another page or from the API, and the run does not always change.
    Work.broadcast()

    if result == :go and run.finished_at == nil,
      do: {:reply, :ok, runner(state, run, nil, fn -> Runner.go(run) end)},
      else: {:reply, :ok, state}
  end

  # Another open question can stop the same step.
  defp still_waits?(run, question) do
    Enum.any?(
      Questions.open(run),
      &(&1.needed_step == nil or &1.needed_step <= question.needed_step)
    )
  end

  # A program that looks directly after its answer must not see the old state. With an open attempt, for
  # example the test of the owner, the runner would not change the state again.
  defp goes_on(run) do
    if run.state == "waits" and run |> Attempts.list() |> Attempts.open() == nil,
      do: Work.update(run, state: "starting", message: nil)
  end

  defp stop_steps(state, run, how \\ {"stopped", "stop", []}) do
    {end_state, by, changes} = how
    # The process first, so that it does not start another step.
    state = kill_runners(state, run)

    case Runner.halt(run) do
      :ok ->
        Questions.close(Questions.open(run), by, nil)
        finish(run, end_state, changes)
        {:reply, :ok, state}

      error ->
        {:reply, error, state}
    end
  end

  defp stop_single(state, %{id: id} = run, how \\ {"stopped", "stop", []}) do
    {end_state, by, changes} = how
    program = state.programs[id]
    if program, do: Process.exit(program, :kill)

    result =
      if run.place == "rex" and run.session do
        case Rex.close(run) do
          {:error, message} -> if message =~ "not found", do: :ok, else: {:error, message}
          :ok -> :ok
        end
      else
        :ok
      end

    if result == :ok do
      Questions.close(Questions.open(run), by, nil)
      finish(run, end_state, changes)
    end

    {:reply, result, %{state | programs: Map.delete(state.programs, id)}}
  end

  defp cast(:places, state), do: {:noreply, places(state)}

  # A run that works goes on, and so does one whose own push closed the ticket. A failed run only gets the time.
  defp cast(:closed, state) do
    runs =
      Repo.all(
        from(r in Run,
          where: is_nil(r.ticket_closed_at),
          where: is_nil(r.finished_at) or r.state == "failed",
          where: r.state not in ~w(starting working)
        )
      )

    state =
      for run <- runs,
          closed_at = closed_at(run),
          not Work.goes_on?(run, closed_at),
          reduce: state do
        state -> close(state, run, closed_at)
      end

    # The tabs of a closed ticket with no step to do. A close that failed comes here again (#35).
    for run <- Koba.Work.Tabs.left(), do: Koba.Work.Tabs.close_later(run)

    {:noreply, state}
  end

  # The process of a headless step ends first, so that it reads no result of a program that Koba ended.
  # An action program goes on, and the run is paused after it.
  defp cast({:pause, id}, state) do
    case Work.get(id) do
      %Run{finished_at: nil, pause: "pausing"} = run ->
        attempt = run |> Attempts.list() |> Attempts.open()
        state = if Koba.Work.Pause.action?(attempt), do: state, else: kill_runners(state, run)
        Task.Supervisor.start_child(@tasks, fn -> Koba.Work.Pause.finish(run) end)
        {:noreply, state}

      _ ->
        {:noreply, state}
    end
  end

  defp cast({:continue, id, text}, state) do
    case Work.get(id) do
      %Run{finished_at: nil, pause: nil, mode: "steps"} = run ->
        busy? = Enum.any?(state.runners, fn {_, {run_id, _, _}} -> run_id == id end)

        if busy?,
          do: {:noreply, state},
          else: {:noreply, runner(state, run, nil, fn -> Runner.continue(run, text) end)}

      _ ->
        {:noreply, state}
    end
  end

  defp cast({:news, id}, state) do
    # A line can come after the read that works now, so another read follows it.
    if id in state.reads do
      {:noreply, %{state | again: MapSet.put(state.again, id)}}
    else
      case Work.get(id) do
        %Run{finished_at: nil} = run -> {:noreply, begin(state, [run], false)}
        _ -> {:noreply, state}
      end
    end
  end

  defp cast({:stuck, run, attempt, reason}, state) do
    # The attempt can end before this, and then its process works on the next one.
    open = run |> Attempts.list() |> Attempts.open()

    if open && open.id == attempt && Work.get(run.id).finished_at == nil do
      state = kill_runners(state, run)
      # Without this time, the next look does not count the attempt and does not come here again.
      Attempts.update(open, watched_at: nil)
      {:noreply, runner(state, run, nil, fn -> Runner.ended(run, attempt, reason) end)}
    else
      {:noreply, state}
    end
  end

  defp info(:start, state), do: {:noreply, calm(state)}

  defp info(:closed, state), do: cast(:closed, state)

  # A start that waited for the end of an outage.
  defp info({:launch, run, step}, state) do
    {:reply, _, state} = call({:launch, run, step}, nil, state)
    {:noreply, state}
  end

  defp info(:tick, state) do
    if rem(state.count, @closed) == 0, do: closed_tickets()
    if rem(state.count, @closed) == 0 and state.started?, do: other_tabs()
    state = state |> look() |> calm()
    Process.send_after(self(), :tick, state.tick)
    {:noreply, state}
  end

  # These runs have a place now. Their process asks for it one more time, with a lock. A run whose process still
  # works cannot start here, so the end of this process asks for the look again (#115).
  defp info({:places, ids}, state) do
    busy = for id <- ids, Enum.any?(state.runners, fn {_, {run, _, _}} -> run == id end), do: id
    state = %{state | missed: Enum.into(busy, state.missed)}

    ready =
      for id <- ids,
          not Enum.any?(state.runners, fn {_, {run, _, _}} -> run == id end),
          %Run{finished_at: nil, queued_at: %DateTime{}} = run <- [Work.get(id)],
          do: run

    start = fn run, state ->
      step = run.queued_step
      runner(state, run, step, fn -> Runner.go(run, step: step) end)
    end

    {:noreply, Enum.reduce(ready, state, start)}
  end

  # An outage ended the process of a step, or the look at it.
  defp info({:again, id, step, since} = message, state) do
    if id in state.reads or Enum.any?(state.runners, fn {_, {run, _, _}} -> run == id end) do
      later(state, message)
      {:noreply, state}
    else
      run = Work.get(id)
      server = self()

      # No look may start a step at the same time.
      work = fn ->
        try do
          Runner.after_outage(run, step, since)
        after
          send(server, {:read, id})
        end
      end

      if run && run.finished_at == nil,
        do: {:noreply, runner(%{state | reads: MapSet.put(state.reads, id)}, run, step, work)},
        else: {:noreply, state}
    end
  end

  defp info(:look, state), do: {:noreply, look(state)}

  defp info({:read, id}, state) do
    if id in state.again, do: news(id)

    {:noreply,
     %{state | reads: MapSet.delete(state.reads, id), again: MapSet.delete(state.again, id)}}
  end

  defp info({:DOWN, _ref, :process, pid, reason}, state) do
    case Enum.find(state.programs, fn {_, program} -> program == pid end) do
      {id, _} ->
        if reason not in [:normal, :killed] do
          finish(Work.get(id), "failed", message: "Koba could not start the agent")
        end

        {:noreply, %{state | programs: Map.delete(state.programs, id)}}

      nil ->
        {runner, runners} = Map.pop(state.runners, pid)
        {recovery, recovering} = Map.pop(state.recovering, pid)
        state = %{state | runners: runners, recovering: recovering}

        {:noreply, state |> recover(runner, reason, recovery) |> missed(runner)}
    end
  end

  # The process of a run ended, and a look found a place for this run before. So Koba looks again now.
  defp missed(state, {id, _step, _since}) do
    if MapSet.member?(state.missed, id) and
         not Enum.any?(state.runners, fn {_, {run, _, _}} -> run == id end),
       do: places(%{state | missed: MapSet.delete(state.missed, id)}),
       else: state
  end

  defp missed(state, nil), do: state

  defp recover(state, nil, _reason, _recovery), do: state

  defp recover(state, _runner, reason, _recovery) when reason in [:normal, :killed, :shutdown],
    do: state

  defp recover(state, {id, step, since}, reason, recovery) do
    cond do
      recovery == :report ->
        Logger.error("Koba could not record a runner failure for #{id}")
        state

      outage?(reason) ->
        later(state, {:again, id, step, since})
        state

      Enum.any?(state.runners, fn {_, {run, _, _}} -> run == id end) ->
        state

      true ->
        # Resume checks the last durable attempt. It never repeats an uncertain effect.
        # If that recovery also fails, retain the evidence and stop this run only.
        stage = if recovery == :resume, do: :report, else: :resume

        runner(
          state,
          %Run{id: id},
          step,
          fn ->
            case Work.get(id) do
              %Run{finished_at: nil} = run when stage == :resume -> Runner.resume(run)
              %Run{finished_at: nil} = run -> Runner.crashed(run)
              _ -> :ok
            end
          end,
          stage
        )
    end
  end

  # The database answered.
  defp calm(state) do
    if Database.down?(), do: Database.answers(true)
    %{state | wait: Database.first()}
  end

  defp outage?({error, stack}) when is_list(stack), do: Database.outage?(error)
  defp outage?(_reason), do: false

  # After an outage, `step` is the step that the owner selected.
  defp runner(state, run, step, work, recovery \\ nil) do
    {:ok, pid} = Task.Supervisor.start_child(@tasks, work)
    Process.monitor(pid)
    runner = {run.id, step, DateTime.utc_now(:second)}
    recovering = if recovery, do: Map.put(state.recovering, pid, recovery), else: state.recovering
    %{state | runners: Map.put(state.runners, pid, runner), recovering: recovering}
  end

  # On Rex, a runner that ends in the middle can leave a tab that Koba does not know. It sees the
  # stop by itself.
  defp kill_runners(state, %{place: "rex"}), do: state

  defp kill_runners(state, %{id: id}) do
    {own, others} = Map.split_with(state.runners, fn {_, {run, _, _}} -> run == id end)

    for {pid, _} <- own do
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      # Nothing of it may write after the stop.
      receive do: ({:DOWN, ^ref, :process, _, _} -> :ok)
    end

    %{state | runners: others, recovering: Map.drop(state.recovering, Map.keys(own))}
  end

  # GitHub has 7, and Linear has APP-7.
  defp closed_at(run) do
    number =
      if run.number =~ ~r/\A\d+\z/, do: String.to_integer(run.number), else: run.number

    # Linear gives the time with milliseconds, and the column keeps only seconds.
    case Board.closed_at(run.repository, number) do
      %DateTime{} = at -> DateTime.truncate(at, :second)
      other -> other
    end
  end

  defp close(state, %{state: "failed"} = run, closed_at) do
    Work.update(run, ticket_closed_at: closed_at)
    state
  end

  defp close(state, run, closed_at) do
    how = {"ended", "ticket", [ticket_closed_at: closed_at]}

    # Without an answer of Rex, the next look tries it again.
    {:reply, _result, state} =
      if run.mode == "steps", do: stop_steps(state, run, how), else: stop_single(state, run, how)

    state
  end

  defp select(state, question, answer) do
    Questions.select(question, answer)
    Work.broadcast()
    {:reply, {:ok, :selected}, state}
  end

  defp send_answers(state, run, answers) do
    questions = Enum.map(answers, &elem(&1, 0))
    done = fn -> Questions.answered(answers) end
    deliver(state, run, message(answers), questions, done)
  end

  defp message(answers) do
    texts =
      for {question, answer} <- answers do
        own = if answer in Question.names(question), do: "", else: " (the words of the owner)"
        "Question: #{question.parts["question"]}\nAnswer#{own}: #{answer}"
      end

    Enum.join(["The owner answered." | texts], "\n\n")
  end

  # Gives the message to the agent, in its terminal or with a new start of its program. `done`
  # closes the questions: after a terminal took the message, but before a program starts, because
  # the program opens them again when it cannot give the message.
  defp deliver(state, run, message, questions, done) do
    run = settle(state.programs[run.id], run)

    start = fn run ->
      done.()
      {:reply, :ok, program(state, run, message, questions)}
    end

    cond do
      error = scope_error(run) ->
        {:reply, error, state}

      Map.has_key?(state.programs, run.id) and run.state != "waits" and !run.finished_at ->
        {:reply, {:error, "The agent works now. Stop it, or wait for its answer."}, state}

      run.finished_at ->
        case reopen(run) do
          {:ok, run} -> start.(run)
          error -> {:reply, error, state}
        end

      run.place == "rex" and run.state == "asks" ->
        {:reply, {:error, "The terminal shows a question. Answer it with a key first."}, state}

      run.place == "rex" ->
        case Rex.alive?(run) do
          :unknown ->
            {:reply,
             {:error, "The Rex session status is unknown. Inspect Rex before you continue."},
             state}

          :no ->
            start.(run)

          :yes ->
            with :ok <- Rex.send_text(run, message) do
              done.()
              Work.update(run, state: "working", message: nil)
              {:reply, :ok, state}
            else
              error -> {:reply, error, state}
            end
        end

      true ->
        start.(run)
    end
  end

  defp scope_error(run) do
    case RexScope.check(run) do
      :ok -> nil
      error -> error
    end
  end

  # The agent said its last word, but its program needs a moment to end. Without this wait, it would
  # write its old message over the new state, and two programs would have the same conversation.
  defp settle(program, %{place: "headless", state: "waits"} = run) when program != nil do
    ref = Process.monitor(program)

    receive do
      {:DOWN, ^ref, :process, _, _} -> Work.get(run.id)
    after
      @end_of_program ->
        Process.demonitor(ref, [:flush])
        %{run | state: "working"}
    end
  end

  defp settle(_program, run), do: run

  defp reopen(run) do
    run
    |> Ecto.Changeset.change(finished_at: nil)
    |> Ecto.Changeset.unique_constraint(:number, name: :work_runs_active)
    |> Repo.update()
    |> case do
      {:ok, run} -> {:ok, run}
      {:error, _} -> {:error, "Another agent already works on this ticket"}
    end
  end

  # When the agent does not get the message, its questions open again.
  defp program(state, run, message, questions) do
    {how, prompt} =
      if Work.talked?(run),
        do: {"resume", message},
        # After an error, the page gives the same words again.
        else:
          {"start",
           if(String.contains?(run.prompt, message),
             do: run.prompt,
             else: String.trim("#{run.prompt}\n\n#{message}")
           )}

    run =
      Work.update(
        run,
        [state: "starting", message: nil] ++ RexScope.location(run, nil, nil, nil, nil)
      )

    command = Koba.Work.Environment.wrap(run, Work.command(run, how, prompt))

    {:ok, pid} =
      Task.Supervisor.start_child(@tasks, fn ->
        if run.place == "rex",
          do: open(run, command, questions),
          else: Lanes.run("agents", fn -> headless(run, command, questions) end)
      end)

    Process.monitor(pid)
    %{state | programs: Map.put(state.programs, run.id, pid)}
  end

  defp open(run, command, questions) do
    result =
      with :ok <- RexScope.check(run), do: Rex.new_location(run.server, Work.label(run), command)

    case result do
      {:ok, session, window, block} ->
        # Without these, nobody could stop the agent.
        Database.wait(fn ->
          Work.update(run, RexScope.location(run, session, window, block, nil))
        end)

      {:error, message} ->
        Database.wait(fn ->
          Questions.reopen(questions)
          finish(run, "failed", message: message)
        end)

      {:unknown, message} ->
        Database.wait(fn ->
          Questions.reopen(questions)

          Work.update(run,
            state: "asks",
            message:
              "Rex did not confirm the session. Inspect Rex before you start again. #{message}"
          )
        end)
    end
  end

  defp headless(run, command, questions) do
    Database.wait(fn -> Work.update(run, state: "working") end)
    {output, status} = Command.run(command, timeout: @limit, env: Work.environment())
    # The agent can work for hours, so an outage must not lose its result.
    Database.wait(fn -> save_end(run, output, status, questions) end)
  end

  defp save_end(run, output, status, questions) do
    before = prompts(run)
    result = Work.result(output)
    run = read(Work.get(run.id))
    cost = run.cost + ((result && result["total_cost_usd"]) || 0)
    if status != 0 and prompts(run) <= before, do: Questions.reopen(questions)

    cond do
      status == 0 and result != nil and result["is_error"] != true ->
        Work.update(run, cost: cost, state: "waits", message: result["result"])

      status == 124 ->
        text = "The agent worked for 4 hours, and Koba stopped it"
        finish(run, "failed", cost: cost, message: text)

      run.state == "failed" ->
        finish(run, "failed", cost: cost)

      true ->
        text = (result && result["result"]) || String.slice(output, -500, 500) || output
        finish(run, "failed", cost: cost, message: text)
    end
  end

  # Claude Code gives this event when it takes a message.
  defp prompts(run), do: Enum.count(run.events, &(&1["event"] == "UserPromptSubmit"))

  defp look(state) do
    slow? = rem(state.count, @slow) == 0

    runs = Repo.all(from(r in Run, where: is_nil(r.finished_at)))

    due =
      for run <- runs,
          run.id not in state.reads,
          run.place == "headless" or run.session != nil or lost_launch?(state, run),
          run.server == nil or slow?,
          do: run

    state = if slow? and Enum.any?(runs, & &1.queued_at), do: places(state), else: state
    # A pause whose programs did not end at the first try.
    if slow?, do: for(%{pause: "pausing"} = run <- runs, do: pause(run.id))
    begin(%{state | count: state.count + 1}, due, slow?)
  end

  # Rex did not confirm the first tab, and no process of this run waits for its reply now.
  defp lost_launch?(state, run) do
    run.mode == "steps" and run.queued_at == nil and
      not Enum.any?(state.runners, fn {_, {id, _, _}} -> id == run.id end)
  end

  # The measure of the computer can take a second. The retry already includes new requests.
  defp places(%{retry: token} = state) when is_reference(token), do: state
  defp places(%{probe: %Task{}} = state), do: %{state | refresh?: true}

  defp places(state) do
    check = state.check_places
    probe = Task.Supervisor.async_nolink(@tasks, fn -> Database.attempt(check) end)
    timer = Process.send_after(self(), {:places_timeout, probe.ref}, @places_limit)
    %{state | probe: probe, probe_timer: timer, refresh?: false}
  end

  defp stop_probe(state) do
    Process.cancel_timer(state.probe_timer)
    %{state | probe: nil, probe_timer: nil}
  end

  defp retry_probe(%{retry: :running} = state, cause) do
    Logger.warning(
      "The queue check failed again (#{cause}). Koba waits for the next regular check."
    )

    %{state | retry: nil, refresh?: false}
  end

  defp retry_probe(state, cause) do
    Logger.warning("The queue check failed (#{cause}). Koba will try once more.")
    token = make_ref()
    Process.send_after(self(), {:retry_places, token}, state.retry_places_ms)
    %{state | retry: token, refresh?: false}
  end

  defp begin(state, runs, check?) do
    server = self()

    for run <- runs do
      Task.Supervisor.start_child(@tasks, fn ->
        try do
          if run.mode == "steps" do
            Runner.look(run, check?)
          else
            case RexScope.check(run) do
              :ok ->
                run = read(run)
                if check? and run.place == "rex", do: check(run)

              {:error, message} ->
                if run.message != message, do: Work.update(run, state: "asks", message: message)
            end
          end
        rescue
          error ->
            if not Database.outage?(error), do: reraise(error, __STACKTRACE__)
            Logger.warning("The database did not answer in a look at an agent.")

            # On Rex, a look also starts the next step, and the outage can come in the middle of it.
            # A headless step has its own process, which goes on by itself.
            if run.mode == "steps" and run.place == "rex",
              do: send(server, {:again, run.id, nil, DateTime.utc_now(:second)})
        after
          send(server, {:read, run.id})
        end
      end)
    end

    %{state | reads: Enum.into(runs, state.reads, & &1.id)}
  end

  @doc false
  def read(run) do
    path = ".koba/runs/#{run.id}/events.jsonl"

    with {:ok, text} <- Work.file(run, path),
         {:ok, %Run{} = run} <- Repo.transaction(fn -> save(run.id, text) end) do
      Work.broadcast()
      run
    else
      _ -> run
    end
  end

  # The read can be slow, and the owner can stop the agent in this time. Two reads can also have the
  # same lines, so the second one waits here.
  defp save(id, text) do
    run =
      Repo.one(from(r in Run, where: r.id == ^id and is_nil(r.finished_at), lock: "FOR UPDATE"))

    with %Run{} <- run, %{} = changes <- Events.changes(text, run) do
      {questions, changes} = Map.pop!(changes, :questions)
      Questions.record(run, questions)
      if Events.prompted?(text, run.seen), do: Messages.got(run)
      Work.save(run, changes)
    end
  end

  defp check(run) do
    alive = if run.state == "ended", do: :no, else: Rex.alive?(run)
    # A stop by the owner can be first.
    run = Work.get(run.id)
    age = DateTime.diff(DateTime.utc_now(), run.changed_at)

    cond do
      run.finished_at != nil or run.session == nil ->
        :ok

      alive == :no ->
        # A pane with an error stays, so that the owner can read it. A start that failed leaves nothing: the
        # page has its text.
        start? = run.state == "failed" and (not Work.talked?(run) or Messages.waiting?(run))
        if (run.state != "failed" or start?) and RexScope.check(run) == :ok, do: Rex.close(run)
        no_tab = if start?, do: [session: nil, block: nil], else: []
        state = if run.state == "failed", do: "failed", else: "ended"
        finish(run, state, [message: run.message] ++ no_tab)

      # Claude Code asks for example if the owner trusts the repository, before the first hook.
      alive == :yes and run.state == "starting" and age >= @quiet ->
        Work.update(run,
          state: "asks",
          message: "The terminal asks something before the agent starts."
        )

      true ->
        :ok
    end
  end

  # The state of the tabs `server` and `e2e` of the open runs, about one time in a minute. A page reads the
  # saved list, and never asks Rex.
  defp other_tabs do
    Task.Supervisor.start_child(@tasks, fn ->
      runs = Repo.all(from(r in Run, where: is_nil(r.finished_at) and r.mode == "steps"))
      for run <- runs, do: Koba.Work.Tabs.refresh(run)
    end)
  end

  defp finish(run, state, changes \\ []) do
    Work.update(run, [state: state, finished_at: DateTime.utc_now(:second)] ++ changes)
  end
end
