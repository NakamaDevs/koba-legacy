defmodule Koba.Work.Aside do
  @moduledoc """
  Takes a ticket out of the way, and brings it back. A ticket that is set aside is paused and out of the order
  of the queue, so the next ticket starts. Its worktree stays. It is not a failure, an end, or a leftover. See
  `docs/specs/k87-pause-and-update.md`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Repo, Work}
  alias Koba.Work.{Pause, QueueLine, Server}

  @longest 300

  @doc """
  Sets a ticket aside: one with an open run, or one that waits in the queue. `why` says the reason, and `by` is
  "page" or "program". It gives `{:ok, line}`.
  """
  def set_aside(repository, number, why, by \\ "page") do
    why = String.trim(why || "")
    run = active(repository, number)
    line = line(repository, number)

    cond do
      why == "" ->
        {:error, "Write why this ticket is set aside"}

      String.length(why) > @longest ->
        {:error, "The reason can have at most #{@longest} characters"}

      line != nil and line.aside_at != nil ->
        {:ok, line}

      run == nil and line == nil ->
        {:error, "This ticket has no open run, and it does not wait in the queue"}

      run != nil and run.mode != "steps" ->
        {:error,
         "This agent has one conversation for all steps, and Koba cannot pause it. Stop it in its place."}

      true ->
        # "Bring back" needs a line, also for a run that a person started.
        line = line || insert(run)

        line =
          update(line,
            aside_at: DateTime.utc_now(),
            aside_why: why,
            aside_step: run && run.step,
            aside_by: by,
            back: false
          )

        if run, do: Pause.pause(run, "aside")
        # The next ticket can start now.
        Server.places()
        Work.broadcast()
        {:ok, line}
    end
  end

  @doc """
  Puts the ticket at the first place of today. Its run goes on at its step, with its conversation. A ticket
  that had no run waits in the queue again.
  """
  def bring_back(repository, number) do
    case line(repository, number) do
      %{aside_at: %DateTime{}} = line ->
        line =
          update(line,
            aside_at: nil,
            aside_why: nil,
            aside_step: nil,
            aside_by: nil,
            back: true,
            due: "today",
            position: first() - 1
          )

        run = line.run_id && Work.get(line.run_id)

        result =
          if run && run.finished_at == nil && run.pause != nil,
            do: Pause.continue(run, nil, "owner", true),
            else: {:ok, run}

        Server.places()
        Work.broadcast()
        with {:ok, _run} <- result, do: {:ok, line}

      _ ->
        {:error, "This ticket is not set aside"}
    end
  end

  @doc "The tickets that are set aside, the newest first."
  def list do
    Repo.all(
      from(l in QueueLine,
        where: is_nil(l.ended_at) and not is_nil(l.aside_at),
        order_by: [desc: l.aside_at]
      )
    )
  end

  @doc "The line of a ticket that is set aside, or nil."
  def of(repository, number) do
    case line(repository, number) do
      %{aside_at: %DateTime{}} = line -> line
      _ -> nil
    end
  end

  @doc "What the page and the reads say about a ticket that is set aside."
  def text(line) do
    by = if line.aside_by == "program", do: "A program", else: "You"
    step = if line.aside_step, do: " at step #{line.aside_step}", else: ""
    "#{by} set this ticket aside#{step}: #{line.aside_why}"
  end

  defp active(repository, number),
    do: Work.of(Work.active(), %{repository: repository, number: number})

  # The open line of the ticket. A line that is set aside comes first.
  defp line(repository, number) do
    Repo.one(
      from(l in QueueLine,
        where:
          l.kind == "ticket" and is_nil(l.ended_at) and
            fragment("lower(?)", l.repository) == ^String.downcase(repository) and
            l.number == ^to_string(number),
        order_by: [desc_nulls_last: l.aside_at, desc: l.id],
        limit: 1
      )
    )
  end

  defp insert(run) do
    Repo.insert!(%QueueLine{
      repository: run.repository,
      number: run.number,
      title: run.title,
      position: last() + 1,
      due: "today",
      run_id: run.id,
      by_hand: true,
      added_at: DateTime.utc_now()
    })
  end

  defp first, do: Repo.one(from(l in QueueLine, select: min(l.position))) || 1
  defp last, do: Repo.one(from(l in QueueLine, select: max(l.position))) || 0

  defp update(line, changes),
    do: line |> Ecto.Changeset.change(changes ++ QueueLine.workspace(line)) |> Repo.update!()
end
