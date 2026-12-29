defmodule Koba.Work.Pause do
  @moduledoc """
  Pauses and continues the run of a ticket. A paused run is open, but no program of it works. Its worktree,
  its conversation, and its step stay. No action here waits for the end of a step. See
  `docs/specs/k87-pause-and-update.md`.

  The pause is in its own fields of the run, so a question, a step, or a late line of an agent cannot remove
  it. `Koba.Work.Runner` starts no attempt of a paused run.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Flow.Detached
  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempts, Messages, Queue, Rex, RexScope, Run, Runner, Server}

  # The steps whose program pushes, merges, releases, or deploys.
  @action [12, 16, 17]
  # An action looks for the end of the programs for so many milliseconds, and then it answers.
  @wait 3_000
  # A headless program needs this time to end after its process.
  @end_of_program 2_500

  @doc "If a pause holds this run. An action program of a run that pauses goes on to its end."
  def holds?(%{pause: nil}, _attempt), do: false
  def holds?(_run, attempt), do: not action?(attempt)

  @doc "If this open attempt is a program that Koba does not interrupt."
  def action?(%{kind: "program", step: step, state: state}),
    do: step in @action and state != "paused"

  def action?(_attempt), do: false

  @doc """
  Pauses the run. It gives `{:ok, run}` with the state `pausing` or `paused` in `run.pause`. A second pause
  changes nothing. `by` is "one", "all" for "Pause all", or "aside".
  """
  def pause(run, by \\ "one", wait? \\ true)

  def pause(%{mode: mode}, _by, _wait?) when mode != "steps",
    do:
      {:error,
       "This agent has one conversation for all steps, and Koba cannot pause it. Stop it in its place."}

  def pause(%{finished_at: %DateTime{}}, _by, _wait?),
    do: {:error, "This run ended, so nothing of it works."}

  def pause(run, by, wait?) do
    {:ok, run} =
      Repo.transaction(fn ->
        case lock(run.id) do
          nil ->
            Work.get(run.id)

          %{pause: nil} = now ->
            Work.save(now, pause: "pausing", paused_at: DateTime.utc_now(), pause_by: by)

          # "Set aside" also takes a run that is already paused.
          now when by == "aside" ->
            Work.save(now, pause_by: by)

          now ->
            now
        end
      end)

    Work.broadcast()

    if run.finished_at do
      {:error, "This run ended, so nothing of it works."}
    else
      if run.pause == "pausing", do: Server.pause(run.id)
      {:ok, if(wait?, do: settled(run.id, @wait), else: run)}
    end
  end

  # The run when it is paused, or as it is after the wait.
  defp settled(id, left) do
    run = Work.get(id)

    if run.pause != "pausing" or left <= 0 do
      run
    else
      Process.sleep(200)
      settled(id, left - 200)
    end
  end

  @doc """
  Ends the programs of a run that pauses, and then says `paused`. `Koba.Work.Server` calls it in a task, and
  again at a later look when the programs did not end. It never says `paused` while the agent can work.
  """
  def finish(run) do
    run = Work.get(run.id)

    if (run && run.finished_at == nil) and run.pause == "pausing" do
      attempt = run |> Attempts.list() |> Attempts.open()

      cond do
        attempt == nil or attempt.state == "paused" or attempt.kind == "owner" ->
          paused(run)

        action?(attempt) ->
          waits(
            run,
            "The program of step #{attempt.step} pushes, merges, releases, or deploys, so Koba does not " <>
              "interrupt it. The run is paused when this program ends."
          )

        true ->
          case end_programs(run, attempt) do
            :ok ->
              Runner.pause_attempt(run)
              paused(run)

            {:error, text} ->
              waits(
                run,
                "Koba could not end the program of step #{attempt.step} yet. It tries again. #{text}"
              )
          end
      end
    else
      :ok
    end
  end

  defp end_programs(%{place: "rex"} = run, %{block: "" <> block} = attempt) do
    tab = %{run | block: block}

    with :ok <- RexScope.check(run, attempt) do
      Rex.finish(tab)

      case Rex.state(tab) do
        state when state in [:ended, :gone] -> :ok
        :yes -> {:error, "Its program in Rex still works."}
        :unknown -> {:error, "Rex does not answer."}
      end
    end
  end

  # Rex did not give the tab yet. The next look finds it, or the attempt never started.
  defp end_programs(%{place: "rex"}, attempt) do
    if (attempt.proof || %{})["rex_launch"] == "claimed",
      do: {:error, "Rex did not say yet where the tab of this step is."},
      else: :ok
  end

  defp end_programs(%{engine: "flow"} = run, attempt), do: Detached.stop(run, attempt)

  # The server ended the process that waits for the program, and the program ends with it.
  defp end_programs(_run, _attempt) do
    Process.sleep(@end_of_program)
    :ok
  end

  defp paused(run) do
    changed(run, pause: "paused", pause_text: nil)
    # The place of this run is free now.
    Server.places()
    :ok
  end

  defp waits(run, text) do
    if run.pause_text != text, do: changed(run, pause_text: text)
    :ok
  end

  # Only a run that still pauses changes, because "Continue" can come at the same time.
  defp changed(run, changes) do
    {count, _} =
      Repo.update_all(
        from(r in Run, where: r.id == ^run.id and r.pause == "pausing" and is_nil(r.finished_at)),
        set: changes
      )

    if count == 1, do: Work.broadcast()
  end

  @doc """
  Continues a paused run in the same step and the same conversation, with an optional message. It gives
  `{:ok, run}`. A run that is not paused does not change. A ticket that is set aside needs "Bring back".
  """
  def continue(run, text \\ nil, author \\ "owner", aside? \\ false) do
    run = Work.get(run.id)
    text = blank(text)

    cond do
      run.finished_at != nil ->
        {:error, "This run ended. Start the ticket again."}

      run.pause == nil ->
        {:ok, run}

      run.pause_by == "aside" and not aside? ->
        {:error, ~s(This ticket is set aside. Use "Bring back".)}

      true ->
        go_on(run, text, author)
    end
  end

  defp go_on(run, text, author) do
    attempt = run |> Attempts.list() |> Attempts.open()
    agent? = attempt != nil and attempt.state == "paused" and attempt.kind in ~w(claude fix)

    # The agent that continues reads the message as a file, so its proof is the one of each message.
    for_later =
      if (text && agent?) and Messages.takes?(run, attempt) do
        message = Messages.save(run, text, nil, author: author, attempt_id: attempt.id)

        with {:error, problem} <- Messages.write(run, attempt, message),
             do: Messages.failed(message, problem)

        nil
      else
        if text, do: Messages.save(run, text, nil, author: author)
        text
      end

    run = Work.update(run, pause: nil, paused_at: nil, pause_by: nil, pause_text: nil)
    Server.continue(run.id, for_later)
    {:ok, run}
  end

  @doc """
  Pauses the queue first, and then all open runs, also the ones that a person started. It gives each run with
  `:ok` or the reason why Koba cannot pause it. A second call does not change the saved state of the queue.
  """
  def pause_all do
    setting = Work.setting()
    if setting.queue_before == nil, do: Work.save_setting(queue_before: setting.queue)
    if setting.queue == "on", do: Queue.pause()

    results =
      for run <- Repo.all(from(r in Run, where: is_nil(r.finished_at), order_by: r.started_at)) do
        case pause(run, "all", false) do
          {:ok, run} -> {run, :ok}
          {:error, text} -> {run, {:error, text}}
        end
      end

    # One short wait for all of them.
    Process.sleep(min(@wait, 1_500))
    for {run, result} <- results, do: {Work.get(run.id), result}
  end

  @doc """
  Continues what `pause_all/0` paused. The queue starts only when it was on before, and keeps the time from
  which it counts its failures. A run that was paused before, or that is set aside, stays so. `permit` says
  for each run if this caller can continue it.
  """
  def continue_all(permit \\ fn _run -> :ok end, author \\ "owner") do
    setting = Work.setting()

    if setting.queue_before == "on" and setting.queue == "off" do
      Work.save_setting(queue: "on")
      Server.places()
    end

    Work.save_setting(queue_before: nil)

    runs =
      Repo.all(
        from(r in Run,
          where: is_nil(r.finished_at) and r.pause_by == "all",
          order_by: r.started_at
        )
      )

    for run <- runs do
      result =
        with :ok <- permit.(run),
             {:ok, _run} <- continue(run, nil, author),
             do: :ok

      {Work.get(run.id), result}
    end
  end

  @doc "The runs that are paused or that pause now, the oldest first."
  def list do
    Repo.all(
      from(r in Run, where: is_nil(r.finished_at) and not is_nil(r.pause), order_by: r.started_at)
    )
  end

  @doc "What the page and the reads say about the pause of a run, or nil."
  def text(%{pause: nil}), do: nil

  def text(%{pause: "pausing"} = run),
    do: run.pause_text || "Koba ends the programs of this step now."

  def text(%{pause_by: "aside"}),
    do: ~s(This ticket is set aside. Nothing of it works. "Bring back" puts it at its step again.)

  def text(%{pause_by: "all"}),
    do: ~s(Paused with "Pause all". Nothing of it works. Its files and its conversation stay.)

  def text(_run), do: "Paused. Nothing of it works. Its files and its conversation stay."

  defp lock(id),
    do: Repo.one(from(r in Run, where: r.id == ^id and is_nil(r.finished_at), lock: "FOR UPDATE"))

  defp blank(nil), do: nil

  defp blank(text) do
    text = text |> String.replace("\0", "") |> String.trim()
    if text != "", do: text
  end
end
