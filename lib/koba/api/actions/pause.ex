defmodule Koba.Api.Actions.Pause do
  @moduledoc """
  The actions that pause and continue the agents, and that take a ticket out of the way. No action waits for
  the end of a step. See `docs/specs/k87-pause-and-update.md`.
  """

  alias Koba.Api.{Act, Answer}
  alias Koba.Work
  alias Koba.Work.{Aside, Pause, Permission}

  @only_page "The last run of this ticket needs a decision of the owner. Only the page can start it again."

  def pause(fields) do
    with {:ok, run} <- open(fields),
         {:ok, run} <- done(Pause.pause(run)),
         do: {:ok, about(run)}
  end

  # The rules of `start` apply, because the agent works again.
  def continue(fields) do
    with {:ok, run} <- open(fields),
         :ok <- permitted(run),
         {:ok, run} <- done(Pause.continue(run, words(fields["message"]), "program")),
         do: {:ok, about(run)}
  end

  # The run waits between two steps for a correction of the review of the runs. The rules of `start` apply.
  def continue_held(fields) do
    with {:ok, run} <- open(fields),
         :ok <- permitted(run),
         {:ok, run} <- done(Koba.RunsReview.Hold.continue(run)),
         do: {:ok, about(run)}
  end

  def pause_all(_fields) do
    results = Pause.pause_all()

    {:ok,
     %{
       state: if(Enum.any?(results, &pausing?/1), do: "started", else: "done"),
       queue: Work.setting().queue,
       runs: Enum.map(results, &line/1)
     }}
  end

  def continue_all(_fields) do
    results = Pause.continue_all(&permitted_text/1, "program")

    {:ok, %{state: "done", queue: Work.setting().queue, runs: Enum.map(results, &line/1)}}
  end

  def set_aside(fields) do
    with {:ok, repository, number} <- ticket(fields),
         {:ok, line} <- done(Aside.set_aside(repository, number, fields["why"], "program")),
         do: {:ok, aside(line)}
  end

  def bring_back(fields) do
    with {:ok, repository, number} <- ticket(fields),
         :ok <- back_permitted(repository, number),
         {:ok, line} <- done(Aside.bring_back(repository, number)),
         do: {:ok, aside(line)}
  end

  # The run of the ticket that is open now.
  defp open(fields) do
    with {:ok, repository, number} <- ticket(fields) do
      case Work.of(Work.active(), %{repository: repository, number: number}) do
        %{finished_at: nil} = run -> {:ok, Work.get(run.id)}
        _ -> {:error, "no_run", "This ticket has no active run."}
      end
    end
  end

  # A ticket that only waits in the queue is not always in the lists of the trackers.
  defp ticket(fields) do
    case Act.find(fields["repository"], fields["number"]) do
      {:ok, name, ticket, _numbers} -> {:ok, name, to_string(ticket.number)}
      _ -> {:ok, fields["repository"], to_string(fields["number"])}
    end
  end

  defp permitted(run),
    do: if(Permission.start?(run), do: :ok, else: {:error, "only_page", @only_page})

  defp permitted_text(run),
    do: if(Permission.start?(run), do: :ok, else: {:error, @only_page})

  defp back_permitted(repository, number) do
    case Aside.of(repository, number) do
      %{run_id: "" <> id} -> if(run = Work.get(id), do: permitted(run), else: :ok)
      _ -> :ok
    end
  end

  # The program is not the owner, and the later sessions must know it.
  defp words(nil), do: nil
  defp words(text), do: "From the API: " <> String.trim(text)

  defp done({:ok, value}), do: {:ok, value}
  defp done({:error, text}), do: {:error, "not_done", Answer.clean(text)}

  defp pausing?({run, _result}), do: run.pause == "pausing"

  defp line({run, result}) do
    %{
      repository: run.repository,
      number: Answer.number(run.number),
      step: run.step,
      pause: run.pause,
      text:
        case result do
          {:error, text} -> Answer.clean(text)
          _ -> Pause.text(run)
        end
    }
  end

  defp about(run) do
    run = Work.get(run.id)

    %{
      repository: run.repository,
      number: Answer.number(run.number),
      # `started` means that Koba still ends the programs. A later read gives `paused`.
      state: if(run.pause == "pausing", do: "started", else: "done"),
      pause: run.pause,
      text: Pause.text(run),
      run: Answer.run(run)
    }
  end

  defp aside(line) do
    %{
      repository: line.repository,
      number: Answer.number(line.number),
      state: "done",
      set_aside: line.aside_at != nil,
      why: line.aside_why,
      step: line.aside_step
    }
  end
end
