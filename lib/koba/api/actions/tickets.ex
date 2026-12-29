defmodule Koba.Api.Actions.Tickets do
  @moduledoc "The actions of a ticket and its runs. See `docs/specs/k84-act-through-mcp.md`."

  alias Koba.Api.{Act, Answer}
  alias Koba.Work
  alias Koba.Work.{Attempts, Rex, Server}

  @ticket ~w(repository number)

  def start(fields),
    do: Act.start(fields["repository"], fields["number"], Map.drop(fields, @ticket))

  def stop(fields), do: Act.stop(fields["repository"], fields["number"])
  def answer(fields), do: Act.answer(to_string(fields["question"]), fields["answer"])

  def say(%{"step" => _} = fields), do: send_words(fields)
  def say(%{"message" => _} = fields), do: send_words(fields)
  def say(_fields), do: {:error, "wrong_arguments", "The action say needs step or message."}

  # The process that sends it checks the questions of the run.
  defp send_words(fields) do
    with {:ok, run} <- newest(fields),
         :ok <- Server.say_from_api(run.id, fields["step"], fields["message"]),
         do: {:ok, about(run)}
  end

  def show_in_rex(fields) do
    with {:ok, run} <- newest(fields),
         {:ok, tab} <- tab(run, fields["step"]) do
      case Rex.show(run, tab) do
        :ok -> {:ok, Map.put(about(run), :shown, "tab")}
        # The tab is closed, and the app shows the session.
        :closed -> {:ok, Map.put(about(run), :shown, "session")}
        {:error, text} -> {:error, "not_done", Answer.clean(text)}
      end
    end
  end

  defp tab(%{session: nil}, _step), do: {:error, "not_done", "This run has no session in Rex."}

  defp tab(%{mode: "steps"} = run, step) do
    case {run |> Attempts.list() |> Attempts.tab(step), step} do
      {nil, nil} -> {:ok, nil}
      {nil, _} -> {:error, "not_done", "This step has no tab in Rex."}
      {attempt, _} -> {:ok, attempt.block}
    end
  end

  defp tab(_run, _step), do: {:ok, nil}

  def stop_push(fields) do
    with {:ok, run} <- newest(fields) do
      if run.finished_at do
        {:error, "no_run", "This ticket has no active run."}
      else
        :ok = Work.allow_push(run, false)
        {:ok, about(run)}
      end
    end
  end

  defp newest(fields) do
    with {:ok, _name, _ticket, numbers} <- Act.find(fields["repository"], fields["number"]) do
      numbers
      |> Enum.flat_map(&Work.runs(fields["repository"], &1))
      |> Enum.max_by(& &1.started_at, DateTime, fn -> nil end)
      |> case do
        nil -> {:error, "no_run", "No agent worked on this ticket."}
        run -> {:ok, run}
      end
    end
  end

  defp about(run) do
    run = Work.get(run.id)
    %{repository: run.repository, number: Answer.number(run.number), run: Answer.run(run)}
  end
end
