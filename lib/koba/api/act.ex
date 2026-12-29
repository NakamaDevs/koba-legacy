defmodule Koba.Api.Act do
  @moduledoc """
  What the API does: it starts and stops the run of a ticket, and answers a question. Each function gives
  `{:ok, map}`, or `{:error, code, text}`. A text has no path of this computer and nothing of the request.
  See `docs/specs/k31-act-from-outside.md`.
  """

  alias Koba.{Board, Cleanup, Observer, ServerMode, Work}
  alias Koba.Api.Answer
  alias Koba.Work.{Permission, Question, Questions, Server}

  @longest 4_000
  @fields %{"start" => ~w(kind place step message), "stop" => [], "answer" => ["answer"]}
  # Each field of the API with its name in the form of the page.
  @form %{
    "kind" => "kind",
    "place" => "place",
    "server" => "server",
    "step" => "step",
    "message" => "text",
    "due" => "due",
    "after" => "after"
  }

  @doc "The body of a request, as `{:ok, fields}` or `{:error, text}`. A wrong value never becomes a default."
  def check(action, body) when is_map(body) do
    wrong = for {name, value} <- body, name in @fields[action], not good?(name, value), do: name

    cond do
      Map.keys(body) -- @fields[action] != [] ->
        {:error, "The body has a field that Koba does not know."}

      wrong != [] ->
        {:error, "Koba cannot use the value of #{Enum.join(wrong, " and ")}. #{help(hd(wrong))}"}

      action == "answer" and body == %{} ->
        {:error, "The body has no answer."}

      true ->
        {:ok, body}
    end
  end

  def check(_action, _body), do: {:error, "The body must be a JSON object."}

  defp good?("kind", value), do: value in Work.kinds()
  defp good?("place", value), do: value in ~w(headless rex)
  defp good?("step", value), do: is_integer(value) and value in 1..20
  defp good?("answer", value), do: text?(value) and byte_size(value) <= @longest
  defp good?("message", value), do: text?(value)

  # The database cannot keep a zero character.
  defp text?(value),
    do: is_binary(value) and String.trim(value) != "" and not String.contains?(value, "\0")

  defp help("kind"), do: "It must be one of #{Enum.join(Work.kinds(), ", ")}."
  defp help("place"), do: "It must be headless or rex."
  defp help("step"), do: "It must be a number from 1 to 20."
  defp help("message"), do: "It must be a text that is not empty."
  defp help("answer"), do: "It must be a text that is not empty, of at most #{@longest} bytes."

  @doc "Starts a run with the function of the button, or gives the active run."
  def start(repository, number, fields),
    do: here(fn -> start_here(repository, number, fields) end)

  # A server refuses each action before all else. See `docs/specs/k36-sign-in-to-the-server.md`.
  defp here(action),
    do: if(ServerMode.on?(), do: error("no_work_here", ServerMode.text()), else: action.())

  defp start_here(repository, number, fields) do
    with nil <- active(repository, [Answer.number(number)]),
         {:ok, name, ticket, numbers} <- find(repository, number),
         nil <- active(name, numbers),
         :ok <- permitted(name, numbers) do
      # The API has no preview, so the start looks at the workspace itself. See K71.
      case Work.start_checked(ticket, form(fields)) do
        {:ok, run} -> {:ok, started(run, true)}
        # Another request can be first.
        {:error, text} -> given(active(name, numbers) || error("not_started", Answer.clean(text)))
      end
    else
      found -> given(found)
    end
  end

  @doc "The fields of a program with the names of the form of the page."
  def form(fields),
    do: for({field, value} <- fields, into: %{}, do: {@form[field], to_string(value)})

  @doc "The open ticket, as `{:ok, repository, ticket, numbers}` or an error. All its numbers are in the last one."
  def find(repository, number) do
    with {:ok, name} <- known(repository),
         {:ok, ticket} <- ticket(name, Answer.number(number)),
         do: {:ok, name, ticket, [ticket.number | ticket.aliases]}
  end

  defp given(%Work.Run{} = run), do: {:ok, started(run, false)}
  defp given(error), do: error

  defp started(run, started?), do: run |> about() |> Map.put(:started, started?)

  @doc "Stops the active run with the function of the button."
  def stop(repository, number), do: here(fn -> stop_here(repository, number) end)

  defp stop_here(repository, number) do
    numbers =
      case open(Observer.known(repository), Answer.number(number)) do
        nil -> [number]
        ticket -> [ticket.number | ticket.aliases]
      end

    with %Work.Run{} = run <- active(repository, numbers),
         :ok <- Work.stop(run) do
      {:ok, about(Work.get(run.id))}
    else
      nil -> error("no_run", "This ticket has no active run.")
      {:error, text} -> error("not_stopped", Answer.clean(text))
    end
  end

  @doc "Answers a question. The answer is a name as the API shows it, or other words."
  def answer(id, answer), do: here(fn -> answer_here(id, answer) end)

  defp answer_here(id, answer) do
    with true <- id =~ ~r/\A[1-9]\d{0,17}\z/,
         %Question{} = question <- Questions.get(String.to_integer(id)),
         {:ok, answer} <- name(question, String.trim(answer)),
         :ok <- Server.answer_from_api(question.id, answer) do
      {:ok, question.run_id |> Work.get() |> about() |> Map.put(:question, question.id)}
    else
      {:error, _code, _text} = error -> error
      _ -> error("unknown_question", "Koba does not know this question.")
    end
  end

  # The API shows `[path]` in place of a path, so two names can look the same.
  defp name(question, answer) do
    names = Question.names(question)

    case Enum.filter(names, &(Answer.clean(&1) == answer)) do
      _ when answer == "" ->
        error("wrong_answer", "The answer is empty.")

      [name] ->
        {:ok, name}

      [_, _ | _] ->
        error("wrong_answer", "Two answers have this name. Use the page of the ticket.")

      [] ->
        {:ok, answer}
    end
  end

  defp about(run),
    do: %{repository: run.repository, number: Answer.number(run.number), run: Answer.run(run)}

  defp active(repository, numbers) do
    active = Work.active()
    Enum.find_value(numbers, &Work.of(active, %{repository: repository, number: &1}))
  end

  defp known(repository) do
    case Observer.known(repository) do
      nil -> error("not_found", "Koba does not know this ticket.")
      name -> {:ok, name}
    end
  end

  # The open ticket, after a read of it when Koba does not know it.
  defp ticket(repository, number) do
    cond do
      found = open(repository, number) -> Board.ticket(repository, found.number)
      Cleanup.closed_at(repository, number) -> error("closed", "This ticket is closed.")
      true -> read(repository, number)
    end
  end

  defp read(repository, number) do
    result = Observer.One.read(repository, number)

    # Another request can have the read that this one could not start.
    case {open(repository, number), result} do
      {%{number: number}, _} ->
        Board.ticket(repository, number)

      {nil, :ok} ->
        error("closed", "This ticket is closed.")

      {nil, {:error, :not_found}} ->
        error("not_found", "Koba does not know this ticket.")

      {nil, {:error, {:early, seconds}}} ->
        error(
          "too_early",
          "Koba does not know this ticket, and it read it a moment ago. " <>
            "It can read it again in #{seconds} seconds."
        )

      {nil, {:error, _}} ->
        error("tracker", "Koba does not know this ticket, and could not read it now.")
    end
  end

  # A saved ticket that is not in this list can be closed.
  defp open(nil, _number), do: nil

  defp open(repository, number) do
    Enum.find(
      Observer.report(repository).tickets,
      &(&1.number == number or number in &1.aliases)
    )
  end

  @doc "`:ok` when a program can start this ticket. See decision 11 of the spec."
  def permitted(repository, numbers) do
    newest =
      numbers
      |> Enum.flat_map(&Work.runs(repository, &1))
      |> Enum.max_by(& &1.started_at, DateTime, fn -> nil end)

    if Permission.start?(newest),
      do: :ok,
      else:
        error(
          "only_page",
          "The last run of this ticket needs a decision of the owner. Only the page can start it again."
        )
  end

  defp error(code, text), do: {:error, code, text}
end
