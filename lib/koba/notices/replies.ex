defmodule Koba.Notices.Replies do
  @moduledoc """
  Part 2 of #104: the owner answers a simple question of Koba in the Discord thread of its project.

  Oshaberi only sends, so Koba reads the thread itself, with a key that can only read. The message of a
  question has a code and a number for each answer, such as `Q41 1`. The owner writes this in the thread, or
  replies to the message with the number. Koba then gives the answer with that number, through the same
  check as the API (K31). So an approval of a release, of a control file, or of a risk stays on the page.

  Only the Discord account of the owner counts: its ID is `discord.owner` in `koba.json`. A message of
  another account changes nothing. A text of Discord is data: Koba takes only the number, and never gives
  the words of a message to an agent.

  This needs `KOBA_DISCORD_TOKEN` in the environment, and `discord.owner` in `koba.json`. Without one of
  them, Koba asks Discord nothing, and its message has no line about an answer.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Notices.{Message, Notice, Reply}
  alias Koba.Work.{Permission, Question, Server}
  alias Koba.{Outside, Repo, Workspace}

  @most 50

  @doc "If Koba can read the answers of the owner now."
  def on?(config), do: owner(config) != nil and token() != nil

  @doc "The line of a message that says how to answer this question, or nil when only the page can."
  def line(config, %Question{} = question) do
    if on?(config) and Permission.answer?(question) do
      answers =
        question
        |> Question.answers()
        |> Enum.with_index(1)
        |> Enum.map_join(", ", fn {answer, number} -> "#{number} = #{plain(answer["name"])}" end)

      "Answer here with `#{code(question)}` and a number: #{answers}."
    end
  end

  def line(_config, _question), do: nil

  def code(question), do: "Q#{question.id}"

  @doc "Reads each thread with an open question, and gives the answers of the owner. Gives their number."
  def work(now) do
    config = Workspace.config()

    if on?(config) do
      threads()
      |> Enum.map(&read(config, &1, now))
      |> Enum.sum()
    else
      0
    end
  end

  # The threads where a delivered message waits for an answer to a question.
  defp threads do
    Repo.all(
      from n in Notice,
        join: m in Message,
        on: m.id == n.message_id,
        where:
          n.kind == "question" and n.discord and is_nil(n.settled_at) and m.state == "delivered" and
            not is_nil(m.thread),
        distinct: true,
        select: m.thread
    )
  end

  defp read(config, thread, now) do
    request =
      Outside.new(
        url: Outside.url(:discord) <> "/channels/#{thread}/messages",
        params: [limit: @most],
        headers: [{"authorization", "Bot " <> token()}],
        user_agent: "koba",
        receive_timeout: 10_000,
        retry: false
      )

    case Req.get(request) do
      {:ok, %{status: 200, body: messages}} when is_list(messages) ->
        owner = owner(config)

        messages
        # Discord gives the newest first. The oldest answer of a question counts.
        |> Enum.reverse()
        |> Enum.filter(&(to_string(get_in(&1, ["author", "id"])) == owner))
        |> Enum.count(&(take(thread, &1, now) == :answered))

      _ ->
        0
    end
  end

  # One message answers one time, also after a new start of Koba.
  defp take(thread, message, now) do
    with {:ok, id, number} <- parse(message),
         row = %{
           thread: thread,
           message: to_string(message["id"]),
           question_id: id,
           result: "read",
           at: now
         },
         {1, _} <- Repo.insert_all(Reply, [row], on_conflict: :nothing) do
      result = give(id, number)
      Repo.update_all(from(r in Reply, where: r.message == ^row.message), set: [result: result])
      if result == "answered", do: :answered, else: :refused
    else
      _ -> :nothing
    end
  end

  # `Q41 2`, or a reply with `2` to the message of Koba that has `Q41`.
  defp parse(message) do
    text = message["content"] |> to_string() |> String.trim()
    asked = to_string(get_in(message, ["referenced_message", "content"]))

    cond do
      match = Regex.run(~r/\AQ(\d{1,12})\s+(\d)\z/i, text) ->
        [_, id, number] = match
        {:ok, String.to_integer(id), String.to_integer(number)}

      text =~ ~r/\A\d\z/ and length(Regex.scan(~r/`Q(\d{1,12})`/, asked)) == 1 ->
        [[_, id]] = Regex.scan(~r/`Q(\d{1,12})`/, asked)
        {:ok, String.to_integer(id), String.to_integer(text)}

      true ->
        :error
    end
  end

  defp give(id, number) do
    question = Repo.get(Question, id)
    answer = question && question |> Question.answers() |> Enum.at(number - 1)

    cond do
      question == nil -> "unknown_question"
      number < 1 or answer == nil -> "wrong_answer"
      true -> result(Server.answer_from_api(id, answer["name"]))
    end
  end

  defp result(:ok), do: "answered"
  defp result({:ok, _}), do: "answered"
  defp result({:error, code, _text}) when is_binary(code), do: code
  defp result(_other), do: "refused"

  @doc "The newest answers that Koba read, for a page."
  def list(limit \\ 50),
    do: Repo.all(from r in Reply, order_by: [desc: r.id], limit: ^limit)

  defp owner(config) do
    case get_in(config, ["discord", "owner"]) do
      id when is_binary(id) and id != "" -> id
      id when is_integer(id) -> Integer.to_string(id)
      _ -> nil
    end
  end

  defp token do
    case System.get_env("KOBA_DISCORD_TOKEN") do
      value when is_binary(value) and value != "" -> value
      _ -> if(Outside.simulated?(), do: "simulated")
    end
  end

  defp plain(text),
    do: text |> to_string() |> String.replace(~r/[\x00-\x1f\x7f`*_~|<>@\\]+/, " ")
end
