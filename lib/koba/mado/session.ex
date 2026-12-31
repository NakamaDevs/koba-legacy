defmodule Koba.Mado.Session do
  @moduledoc """
  The state of one connection of the interface Mado, and what each press of the owner does. It has no
  process: `KobaWeb.MadoSocket` calls it. See `docs/specs/k102-mado-a2ui.md`.

  A press does what the same thing does for the API: `Koba.Api.Actions.run/2` runs each action, with its
  checks, and `Koba.Api.Pages.read/1` reads each page. So this interface can do nothing that those cannot do.

  `act/3` gives the new state, and a job or nil. A job is a function for another process, because an action
  can wait for a tracker or a model. Its result goes to `done/2`. `flush/1` gives the messages for the client.
  """

  alias Koba.Api.{Actions, Answer, Fault, Pages}
  alias Koba.Mado.{Choose, Conversations, Request, Screens, Talk, Timeline, Ui}

  @surfaces ~w(tell timeline more)
  @longest 4_000
  @numbers ~w(offset run item)
  # A press that only changes what the owner sees. It is good also while a job works.
  @views ~w(open_talk hide_talk more_timeline more home search more_back more_items)

  def surfaces, do: @surfaces

  @doc "The state of a new connection, with the messages that make the two regions of Home."
  def open do
    %{
      expanded: MapSet.new(),
      hidden: MapSet.new(),
      busy: nil,
      notice: nil,
      limit: 50,
      more: nil,
      releases: Timeline.releases(),
      sent: %{},
      out: [Ui.create("tell"), Ui.create("timeline"), Ui.data("tell", "/request/text", "")]
    }
  end

  @doc "The messages that the client does not have yet: what a press left, and each surface that changed."
  def flush(state) do
    view = view(state)

    {messages, sent} =
      for surface <- @surfaces,
          surface != "more" or state.more != nil,
          reduce: {[], state.sent} do
        {messages, sent} ->
          message =
            Ui.components(surface, apply(Screens, String.to_existing_atom(surface), [view]))

          mark = :erlang.phash2(message)

          if sent[surface] == mark,
            do: {messages, sent},
            else: {messages ++ [message], Map.put(sent, surface, mark)}
      end

    {state.out ++ messages, %{state | out: [], sent: sent}}
  end

  # What the surfaces show now. It also keeps the run of a conversation, and ends a conversation whose
  # work is at its end.
  defp view(state) do
    questions = Answer.questions().questions

    talks =
      for conversation <- Conversations.list() do
        if conversation.state == "open" or MapSet.member?(state.expanded, conversation.id),
          do: settle(conversation, Talk.story(conversation)),
          else: {conversation, nil}
      end

    conversations = Enum.map(talks, &elem(&1, 0))

    done =
      for conversation <- conversations,
          entry <- conversation.entries,
          entry.kind in ~w(result refused) do
        %{
          key: "e#{entry.id}",
          at: entry.at,
          repository: conversation.repository,
          number: conversation.number,
          line: entry.text,
          kind: if(entry.kind == "result", do: "Done", else: "Refused"),
          talk: conversation.id
        }
      end

    Map.merge(state, %{
      conversations: conversations,
      stories: Map.new(talks, fn {conversation, story} -> {conversation.id, story} end),
      questions: questions,
      entries: Timeline.entries(state.releases, questions, done),
      by_ticket: Conversations.by_ticket()
    })
  end

  defp settle(%{state: "open"} = conversation, story) do
    linked =
      if story.run && conversation.run_id == nil,
        do: Conversations.link(conversation, run_id: story.run.id),
        else: conversation

    if story.ended,
      do:
        (fn closed -> {closed, Talk.story(closed)} end).(Conversations.close(linked, story.ended)),
      else: {linked, story}
  end

  defp settle(conversation, story), do: {conversation, story}

  @doc "A message of Koba that changes what a region shows."
  def info(state, :releases_read), do: %{state | releases: Timeline.releases()}
  def info(state, _message), do: state

  ## What the owner presses

  @doc "Does one action of the client. The name and the context are data of the client, so each one is checked."
  def act(%{busy: "" <> _} = state, name, _context) when name not in @views,
    do: {%{state | notice: "Koba still works on your last press. Wait for its result."}, nil}

  def act(state, name, context), do: press(%{state | notice: nil}, name, context)

  defp press(state, "request", context) do
    words = context |> Map.get("text") |> words()
    talk = context["conversation"] && Conversations.get(context["conversation"])

    cond do
      words == "" ->
        {%{state | notice: "Write what you want first."}, nil}

      talk ->
        talk = talk |> Conversations.open() |> Conversations.add("words", words)
        state = state |> show(talk) |> out(Ui.data("tell", "/talk/c#{talk.id}", ""))
        understand(state, talk, words)

      true ->
        talk = Conversations.start(words)
        understand(state |> show(talk) |> out(Ui.data("tell", "/request/text", "")), talk, words)
    end
  end

  defp press(state, "choose", %{"conversation" => id, "index" => index}) when is_integer(index) do
    with %{} = talk <- Conversations.get(id),
         %{kind: "candidates", data: %{"proposals" => proposals}} <- Conversations.pending(talk),
         %{} = proposal <- Enum.at(proposals, index) do
      talk = Conversations.add(talk, "press", Screens.label(proposal))
      {propose(state, talk, proposal), nil}
    else
      _ -> {state, nil}
    end
  end

  defp press(state, "do", %{"conversation" => id}) do
    with %{} = talk <- Conversations.get(id),
         %{kind: "proposal", data: proposal} <- Conversations.pending(talk) do
      execute(state, Conversations.add(talk, "press", "Do it"), proposal)
    else
      _ -> {state, nil}
    end
  end

  # The form of the action in More, with the fields of the proposal. Nothing runs.
  defp press(state, "change", %{"conversation" => id}) do
    with %{} = talk <- Conversations.get(id),
         %{kind: "proposal", data: %{"action" => name, "fields" => fields}} <-
           Conversations.pending(talk) do
      Conversations.add(talk, "press", "Change")
      {form(state, name, fields, talk.id), nil}
    else
      _ -> {state, nil}
    end
  end

  # The question and the answer must be the ones that Koba has. `Koba.Api.Act` checks the right again.
  defp press(state, "answer", %{"question" => id, "answer" => answer}) do
    question = Enum.find(Answer.questions().questions, &(&1.id != nil and &1.id == id))

    if question && not question.only_page && Enum.any?(question.answers, &(&1.name == answer)) do
      number = to_string(question.number)
      known = Conversations.by_ticket()[{String.downcase(question.repository), number}]

      talk =
        (known && Conversations.get(known)) ||
          Conversations.start("Answer for #{question.repository} #{number}")

      run = question.repository |> Koba.Work.runs(number) |> List.first()

      talk =
        talk
        |> Conversations.link(
          repository: question.repository,
          number: number,
          run_id: run && run.id
        )
        |> Conversations.open()

      proposal = %{"action" => "answer", "fields" => %{"question" => id, "answer" => answer}}
      execute(state, Conversations.add(talk, "press", "Answer: #{answer}"), proposal)
    else
      {%{state | notice: "Koba does not have this question or this answer now."}, nil}
    end
  end

  defp press(state, "close_talk", %{"conversation" => id}) do
    if talk = Conversations.get(id), do: Conversations.close(talk, "You closed the conversation.")
    {state, nil}
  end

  defp press(state, "open_talk", %{"conversation" => id}) do
    if talk = Conversations.get(id), do: {show(state, talk), nil}, else: {state, nil}
  end

  defp press(state, "hide_talk", %{"conversation" => id}) when is_integer(id) do
    {%{state | expanded: MapSet.delete(state.expanded, id), hidden: MapSet.put(state.hidden, id)},
     nil}
  end

  defp press(state, "more_timeline", _context), do: {%{state | limit: state.limit + 50}, nil}
  defp press(state, "more", _context), do: {more(state, ""), nil}

  defp press(%{more: %{}} = state, "home", _context),
    do: {out(%{state | more: nil, sent: Map.delete(state.sent, "more")}, Ui.delete("more")), nil}

  defp press(state, "search", context), do: {more(state, words(context["text"])), nil}

  defp press(state, "more_back", _context) when state.more != nil,
    do: {put_in(state.more.open, nil) |> put_in([:more, :result], nil), nil}

  defp press(state, "more_items", _context) when state.more != nil,
    do: {update_in(state.more.limit, &(&1 + 20)), nil}

  defp press(state, "open_action", %{"name" => name}) do
    if name in Actions.names(), do: {form(state, name, %{}, nil), nil}, else: {state, nil}
  end

  defp press(state, "open_page", %{"name" => name}) do
    case Enum.find(Pages.all(), &(&1.name == name)) do
      nil ->
        {state, nil}

      page ->
        state = more(state, (state.more && state.more.search) || "")
        state = put_in(state.more.open, %{kind: :page, name: name, answer: nil})
        state = out(state, Ui.data("more", "/form", Map.new(page.fields, &{&1, ""})))
        if (page[:needs] || []) == [], do: read(state, name, %{}), else: {state, nil}
    end
  end

  defp press(
         %{more: %{open: %{kind: :page, name: name}}} = state,
         "read_page",
         %{"name" => name} = context
       ) do
    fields =
      case Jason.decode(to_string(context["next"])) do
        {:ok, %{} = next} -> Map.delete(next, "name")
        _ -> filled(context)
      end

    read(state, name, fields)
  end

  # A name that Koba does not have gets the error of `Koba.Api.Actions`, as each other program gets it.
  defp press(state, "run_action", %{"name" => "" <> name} = context) do
    proposal = %{"action" => name, "fields" => filled(context)}

    talk =
      (context["conversation"] && Conversations.get(context["conversation"])) ||
        Conversations.start("More: #{Ui.plain(name, 80)}")

    execute(
      state,
      Conversations.add(talk, "press", "Do it: #{Screens.label(proposal)}"),
      proposal
    )
  end

  defp press(state, _name, _context), do: {state, nil}

  ## The words of the owner

  defp understand(state, talk, words) do
    context = %{repository: talk.repository, number: talk.number}

    case Request.read(words, Request.world(), context) do
      {:proposal, proposal} ->
        {propose(state, talk, proposal), nil}

      {:candidates, text, proposals} ->
        Conversations.add(talk, "candidates", text, %{"proposals" => proposals})
        {state, nil}

      {:ask, text} ->
        Conversations.add(talk, "question", text)
        {state, nil}

      {:read, :status} ->
        talk
        |> Conversations.add("result", status())
        |> Conversations.close("Koba only read. Nothing changed.")

        {state, nil}

      {:read, {:ticket, repository, number}} ->
        talk
        |> Conversations.link(repository: repository, number: number)
        |> Conversations.add(
          "result",
          "Koba shows the ticket #{repository} #{number} in More. Nothing changed."
        )

        state = more(state, "")
        state = put_in(state.more.open, %{kind: :page, name: "ticket", answer: nil})
        read(state, "ticket", %{"repository" => repository, "number" => number})

      :unknown ->
        if Choose.on?() do
          history = Enum.map_join(Talk.story(talk).lines, "\n", &"#{&1.who}: #{&1.text}")
          id = talk.id
          job = fn -> {:chosen, id, words, safe(fn -> Choose.ask(words, history) end)} end
          {%{state | busy: "The rules of Koba do not read these words. Koba asks a model."}, job}
        else
          {unknown(state, talk, words), nil}
        end
    end
  end

  defp propose(state, talk, %{"action" => name} = proposal) do
    text = "#{Screens.label(proposal)}. #{Request.about(name)}."
    Conversations.add(talk, "proposal", text, proposal)
    state
  end

  defp unknown(state, talk, words) do
    Conversations.add(talk, "question", "I did not understand. Here is More.")
    more(state, words)
  end

  defp status do
    status = Answer.status()
    active = map_size(Koba.Work.active())
    paused = length(status.paused)

    "Koba #{status.version}. #{status.questions} questions wait for you. #{active} runs are open, " <>
      "and #{paused} of them have a pause. The queue is #{status.queue}. " <>
      "Koba reads #{length(status.repositories)} repositories."
  end

  ## An action and a page

  defp execute(state, talk, %{"action" => name, "fields" => fields} = proposal) do
    id = talk.id
    job = fn -> {:acted, id, proposal, safe(fn -> Actions.run(name, fields) end)} end
    {%{show(state, talk) | busy: "Koba does it: #{Screens.label(proposal)}."}, job}
  end

  defp read(state, name, fields) do
    fields =
      for {key, value} <- Map.put(fields, "name", name), into: %{} do
        number? = key in @numbers and is_binary(value) and value =~ ~r/\A\d{1,10}\z/
        {key, if(number?, do: String.to_integer(value), else: value)}
      end

    job = fn -> {:page, name, safe(fn -> Pages.read(fields) end)} end
    {%{state | busy: "Koba reads the page #{name}."}, job}
  end

  # The error of a function has no text of the request for the client. The log has its name.
  defp safe(function) do
    function.()
  catch
    kind, reason ->
      Fault.log(kind, reason, __STACKTRACE__)
      {:error, "error", "Koba has an error. Its log has the reason."}
  end

  @doc "The result of a job."
  def done(state, {:acted, id, proposal, result}) do
    state = %{state | busy: nil}
    talk = Conversations.get(id)
    label = Screens.label(proposal)

    shown =
      case result do
        {:ok, answer} ->
          talk = Conversations.add(talk, "result", "#{label}: done. #{short(answer)}")
          talk = Conversations.link(talk, links(proposal["fields"], answer))

          if (talk.repository == nil or talk.number == nil) and talk.plan_id == nil,
            do:
              Conversations.close(
                talk,
                "Koba did it. This conversation has no work that goes on."
              )

          {:ok, "Koba did it: #{label}.", answer}

        {:error, code, text} ->
          Conversations.add(talk, "refused", "#{label}: Koba did not do it. #{code}: #{text}")
          {:error, "Koba did not do it. #{code}: #{text}", %{}}
      end

    case state do
      %{more: %{open: %{kind: :action}}} -> put_in(state.more.result, shown)
      _ -> state
    end
  end

  def done(state, {:page, name, result}) do
    answer =
      case result do
        {:ok, answer} ->
          {:ok, "Koba read the page #{name} at #{Ui.time(DateTime.utc_now())}.", answer}

        {:error, code, text} ->
          {:error, "Koba did not read the page. #{code}: #{text}", %{}}
      end

    case %{state | busy: nil} do
      %{more: %{open: %{kind: :page, name: ^name}}} = state ->
        put_in(state.more.open[:answer], answer)

      state ->
        state
    end
  end

  def done(state, {:chosen, id, words, result}) do
    state = %{state | busy: nil}
    talk = Conversations.get(id)

    with {:ok, %{"action" => name} = choice} when name != "none" <- result,
         {:proposal, proposal} <- Request.checked(choice) do
      propose(state, talk, proposal)
    else
      :refused ->
        text = "A model named an action or a field that Koba does not have. Koba did nothing."
        unknown(state, Conversations.add(talk, "refused", text), words)

      _ ->
        unknown(state, talk, words)
    end
  end

  # The ticket of the fields, and the run or the plan of the answer.
  defp links(fields, answer) do
    run = is_map(answer[:run]) && answer.run[:id]

    [
      repository: answer[:repository] || fields["repository"],
      number:
        (fields["number"] || answer[:number]) && to_string(fields["number"] || answer[:number]),
      run_id: if(is_binary(run), do: run),
      plan_id: if(is_integer(answer[:plan]), do: answer.plan)
    ]
  end

  # The simple values of an answer, in one line.
  defp short(answer) do
    answer
    |> Enum.filter(fn {key, value} ->
      key != :action and (is_binary(value) or is_number(value) or is_boolean(value))
    end)
    |> Enum.sort()
    |> Enum.map_join(", ", fn {key, value} -> "#{key}: #{Ui.plain(value, 120)}" end)
    |> String.slice(0, 600)
  end

  ## More

  defp more(state, search) do
    state =
      if state.more,
        do: state,
        else:
          out(
            %{state | more: %{open: nil, result: nil, limit: 10, search: ""}},
            Ui.create("more")
          )

    state = put_in(state.more.search, search)

    out(
      %{state | more: %{state.more | open: nil, result: nil}},
      Ui.data("more", "/more/search", search)
    )
  end

  defp form(state, name, fields, talk) do
    action = Enum.find(Actions.list().actions, &(to_string(&1.name) == name))
    state = more(state, (state.more && state.more.search) || "")

    values =
      Map.new(action.fields, &{to_string(&1.name), to_string(fields[to_string(&1.name)] || "")})

    state = put_in(state.more.open, %{kind: :action, name: name, conversation: talk})
    out(state, Ui.data("more", "/form", values))
  end

  # The fields of a form: each name of the context with `f_`, without the empty ones.
  defp filled(context) do
    for {"f_" <> name, value} <- context,
        text = words(value),
        text != "",
        into: %{},
        do: {name, text}
  end

  defp show(state, talk),
    do: %{
      state
      | expanded: MapSet.put(state.expanded, talk.id),
        hidden: MapSet.delete(state.hidden, talk.id)
    }

  defp out(state, message), do: %{state | out: state.out ++ [message]}

  defp words(value) when is_binary(value),
    do:
      value
      |> String.replace_invalid()
      |> String.replace("\0", "")
      |> String.trim()
      |> String.slice(0, @longest)

  defp words(value) when is_number(value) or is_boolean(value), do: to_string(value)
  defp words(_value), do: ""
end
