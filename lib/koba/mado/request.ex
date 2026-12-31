defmodule Koba.Mado.Request do
  @moduledoc """
  Reads the words of the owner and says what Koba proposes. It uses rules and no model, and it does nothing
  itself: a proposal runs only after "Do it". See `docs/specs/k102-mado-a2ui.md`.

  `read/3` gives one of:

    * `{:proposal, %{"action" => name, "fields" => fields}}`, with an action of `Koba.Api.Actions`
    * `{:candidates, text, proposals}`, when more than one ticket or repository matches
    * `{:ask, text}`, one short question
    * `{:read, :status}` or `{:read, {:ticket, repository, number}}`, which only read
    * `:unknown`
  """

  alias Koba.Api.{Actions, Answer}

  @all ~r/\b(all|everything|todo|todos|todas)\b/
  @queue ~r/\b(queue|cola)\b/
  @enqueue ~r/\b(enqueue|encola|encolar)\b/
  @add ~r/\b(add|put|agrega|agregar|anade|anadir|pon|poner|mete)\b/
  @stop ~r/\b(stop|deten|detener|parar|cancel|cancela|cancelar)\b/
  @pause ~r/\b(pause|pausa|pausar)\b/
  @continue ~r/\b(continue|resume|continua|continuar|sigue|seguir|reanuda|reanudar)\b/
  @status ~r/\b(status|estado|state)\b|how is it going|como va|what is running|que corre/
  @show ~r/\b(show|open|see|ver|muestra|mostrar|abre|abrir|ensename)\b/
  @start ~r/\b(start|begin|run|empieza|empezar|inicia|iniciar|comienza|comenzar|arranca|arrancar)\b|work on|trabaja en/
  @answer ~r/^\s*(?:answer|responde|respondo|contesta|respuesta|mi respuesta es)\b[\s:]*(.+)$/isu
  @named ~r/\b(?:ticket|issue|tiquete|boleto|tarea|numero|number)\s+#?(\d+)\b/
  @most 8

  @doc "What Koba knows now: the repositories, the open tickets, and the questions that wait."
  def world do
    names = Koba.Observer.names() ++ Koba.Planner.repositories()

    %{
      repositories: Enum.uniq_by(names, &String.downcase/1),
      tickets: Answer.tickets().tickets,
      questions: Answer.questions().questions
    }
  end

  @doc """
  Reads the words. `context` can have `:repository` and `:number` of the conversation, for words that name
  no ticket.
  """
  def read(words, world, context \\ %{}) do
    text = fold(words)
    refs = refs(words, text)
    names = repositories(text, world)
    about = %{refs: refs, names: names, world: world, context: context}

    cond do
      found = answer(words, world, context) ->
        found

      text =~ @all and text =~ @pause ->
        proposal("pause_all")

      text =~ @all and text =~ @continue ->
        proposal("continue_all")

      text =~ @queue and text =~ @pause and refs == [] ->
        proposal("queue_pause")

      text =~ @queue and text =~ @start and refs == [] and not (text =~ @add) ->
        proposal("queue_start")

      text =~ @enqueue or (text =~ @queue and (text =~ @add or refs != [])) ->
        ticket("queue_add", about)

      text =~ @stop ->
        ticket("stop", about)

      text =~ @pause ->
        ticket("pause", about)

      text =~ @continue ->
        ticket("continue", about)

      text =~ @status and refs == [] and length(String.split(text)) <= 5 ->
        {:read, :status}

      refs != [] and (text =~ @show or text =~ @status) ->
        ticket(:show, about)

      refs != [] and text =~ @start ->
        ticket("start", about)

      refs != [] ->
        ticket(:show, about)

      true ->
        new_work(words, names, context)
    end
  end

  @doc """
  Checks the choice of a model against the real list of actions. It gives `{:proposal, proposal}`, or
  `:refused` for an action or a field that Koba does not have.
  """
  def checked(%{"action" => name, "fields" => %{} = fields}) when is_binary(name) do
    action = Enum.find(Actions.list().actions, &(to_string(&1.name) == name))
    known = action && Enum.map(action.fields, &to_string(&1.name))
    needed = action && for field <- action.fields, field.needed, do: to_string(field.name)
    simple? = Enum.all?(fields, fn {_name, value} -> scalar?(value) end)

    if action != nil and simple? and Map.keys(fields) -- known == [] and
         needed -- Map.keys(fields) == [],
       do: proposal(name, fields),
       else: :refused
  end

  def checked(_choice), do: :refused

  defp scalar?(value), do: is_binary(value) or is_number(value) or is_boolean(value)

  @doc "What an action does, in the words of the list of actions."
  def about(name) do
    case Enum.find(Actions.list().actions, &(to_string(&1.name) == name)) do
      nil -> ""
      action -> action.about
    end
  end

  defp proposal(action, fields \\ %{}), do: {:proposal, %{"action" => action, "fields" => fields}}

  ## An answer to a question that waits

  defp answer(words, world, context) do
    open =
      for question <- world.questions, question.id != nil, not question.only_page, do: question

    here = Enum.filter(open, &same_ticket?(&1, context))
    open = if here == [], do: open, else: here

    rest =
      case Regex.run(@answer, words) do
        [_, rest] -> String.trim(rest)
        nil -> nil
      end

    name = fold(rest || words)

    matches =
      for question <- open, answer <- question.answers, fold(answer.name) == name do
        {:proposal, proposal} =
          proposal("answer", %{"question" => question.id, "answer" => answer.name})

        proposal
      end

    case {matches, rest, open} do
      {[one], _, _} ->
        {:proposal, one}

      {[_ | _], _, _} ->
        {:candidates, "More than one question has this answer. Which one?", matches}

      {[], nil, _} ->
        nil

      {[], rest, [question]} ->
        proposal("answer", %{"question" => question.id, "answer" => rest})

      {[], _, []} ->
        {:ask, "No question waits for an answer now."}

      {[], _, _} ->
        {:ask, "More than one question waits. Use the buttons of the question in the timeline."}
    end
  end

  defp same_ticket?(question, %{repository: "" <> repository, number: number})
       when number != nil,
       do: same?(question.repository, repository) and same?(question.number, number)

  defp same_ticket?(_question, _context), do: false

  ## A ticket

  defp ticket(action, %{refs: refs, names: names, world: world, context: context}) do
    scope =
      Enum.filter(
        world.tickets,
        &(names == [] or Enum.any?(names, fn n -> same?(n, &1.repository) end))
      )

    found =
      case refs do
        [ref | _] ->
          case for(t <- scope, same?(t.number, ref), do: {t.repository, to_string(t.number)}) do
            [] -> unknown_ticket(ref, names, world, context)
            found -> found
          end

        [] ->
          cond do
            (names == [] and context[:repository]) && context[:number] ->
              [{context.repository, to_string(context.number)}]

            true ->
              for t <- scope, t.agent != nil, do: {t.repository, to_string(t.number)}
          end
      end

    case {found, action} do
      {{:ask, _} = ask, _} ->
        ask

      {[], _} ->
        {:ask, "Which ticket? Write its number, for example #12."}

      {[{repository, number}], :show} ->
        {:read, {:ticket, repository, number}}

      {[{repository, number}], _} ->
        proposal(action, ticket_fields(repository, number))

      {_, :show} ->
        {:ask, "More than one project has this ticket. Write the name of the project."}

      {many, _} ->
        {:candidates, "More than one ticket matches. Which one?", candidates(action, many)}
    end
  end

  defp candidates(action, tickets) do
    for {repository, number} <- Enum.take(tickets, @most),
        do: %{"action" => action, "fields" => ticket_fields(repository, number)}
  end

  defp ticket_fields(repository, number), do: %{"repository" => repository, "number" => number}

  # Koba has no open ticket with this number. With one project, the action itself reads the tracker.
  defp unknown_ticket(ref, names, world, context) do
    cond do
      match?([_], names) -> [{hd(names), ref}]
      names == [] and context[:repository] -> [{context.repository, ref}]
      names == [] and match?([_], world.repositories) -> [{hd(world.repositories), ref}]
      true -> {:ask, "Which project has the ticket #{ref}? Write its name."}
    end
  end

  ## New work, or more words for the work of the conversation

  defp new_work(words, names, context) do
    case {names, context} do
      {[], %{repository: "" <> repository, number: number}} when number != nil ->
        fields = repository |> ticket_fields(to_string(number)) |> Map.put("message", words)
        proposal("say", fields)

      {[], %{repository: "" <> repository}} ->
        proposal("plan_start", %{"repository" => repository, "text" => words})

      {[], _} ->
        :unknown

      {[repository], _} ->
        proposal("plan_start", %{"repository" => repository, "text" => words})

      {many, _} ->
        {:candidates, "More than one project has this name. Which one?",
         for(
           repository <- Enum.take(many, @most),
           do: %{
             "action" => "plan_start",
             "fields" => %{"repository" => repository, "text" => words}
           }
         )}
    end
  end

  ## The words

  # The numbers of tickets in the words: #12, APP-7, "ticket 12".
  defp refs(words, text) do
    hash = for [_, number] <- Regex.scan(~r/#(\d+)/, words), do: number

    linear =
      for [_, key] <- Regex.scan(~r/(?<![\w\/-])([A-Za-z][A-Za-z0-9]{1,9}-\d+)(?![\w-])/, words),
          do: String.upcase(key)

    named = for [_, number] <- Regex.scan(@named, text), do: number
    Enum.uniq(hash ++ linear ++ named)
  end

  # A full name counts before a short one: "example/repo" before "repo".
  defp repositories(text, world) do
    full = Enum.filter(world.repositories, &String.contains?(text, fold(&1)))

    if full != [] do
      full
    else
      Enum.filter(world.repositories, fn name ->
        short = name |> String.split("/") |> List.last() |> fold() |> Regex.escape()
        text =~ Regex.compile!("(?<![\\w/-])#{short}(?![\\w-])", "u")
      end)
    end
  end

  defp same?(left, right), do: fold(to_string(left)) == fold(to_string(right))

  # Lower case and without accents, so "continúa" is "continua".
  defp fold(text) do
    text
    |> String.downcase()
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.trim()
  end
end
