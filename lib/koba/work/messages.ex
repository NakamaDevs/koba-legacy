defmodule Koba.Work.Messages do
  @moduledoc """
  Keeps the words of the owner to an agent, so that none gets lost. Koba saves them before it does anything
  else. The agent has them after the event of Claude Code that it took a message, or after the start of a
  session with these words in its prompt. See `docs/specs/k90-one-true-state.md`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Repo, Work}
  alias Koba.Work.{Events, Message, Rex}

  # The agent has the words in these states.
  @arrived ~w(got answered)

  @doc """
  Saves the words. Nil and blank words are no message. `fields` can have the author (`owner`, `program`, or
  `koba`), the way (`after` the current command, or `interrupt`), and the attempt that works now.
  """
  def save(run, text, step \\ nil, fields \\ []) do
    if is_binary(text) and String.trim(text) != "" do
      Repo.insert!(
        struct(
          %Message{
            run_id: run.id,
            text: String.trim(text),
            step: step,
            saved_at: DateTime.utc_now()
          },
          fields
        )
      )
    end
  end

  @doc """
  Gives a saved message to the session of an attempt that works: one complete file in the folder of the
  attempt, on its computer. `claude.pl` reads it. See `docs/specs/k85-write-to-a-working-agent.md`.
  """
  def write(run, attempt, message) do
    path = ".koba/runs/#{run.id}/#{attempt.id}/messages/#{message.id}.json"

    text =
      Jason.encode!(%{
        id: to_string(message.id),
        author: message.author,
        text: message.text,
        interrupt: message.way == "interrupt"
      })

    if run.server, do: Rex.write(run.server, path, text), else: write_here(path, text)
  end

  # The file has its name only when it is complete.
  defp write_here(path, text) do
    path = Path.join(Work.home(), path)

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(path <> ".part", text),
         :ok <- File.rename(path <> ".part", path) do
      :ok
    else
      {:error, reason} ->
        {:error, "Koba could not write the message: #{:file.format_error(reason)}"}
    end
  end

  @doc "If the session of this attempt reads the files of `write/3`. An earlier version of Koba did not."
  def takes?(%{server: nil} = run, attempt),
    do: File.dir?(Path.join([Work.home(), ".koba/runs", run.id, attempt.id, "messages"]))

  def takes?(_run, _attempt), do: true

  @doc """
  Reads the proof of each message from the lines of an attempt: a line that the owner typed in the tab, a
  message that Claude Code gave back, and a text of the agent after it. A state changes only with its proof.
  """
  def proof(run, attempt, text) do
    lines =
      for %{"event" => name} = event <- Events.all(text),
          name in ~w(typed got answered),
          do: event

    changed =
      for event <- lines, reduce: false do
        changed -> prove(run, attempt, event) or changed
      end

    if changed, do: Work.broadcast()
    :ok
  end

  defp prove(run, attempt, %{"event" => "typed", "text" => text} = event) do
    with [key, way, words] <- String.split(text, " ", parts: 3),
         false <- Repo.exists?(from(m in of_run(run), where: m.key == ^key)) do
      Repo.insert!(%Message{
        run_id: run.id,
        attempt_id: attempt.id,
        key: key,
        author: "owner",
        way: if(way == "interrupt", do: "interrupt", else: "after"),
        text: words,
        saved_at: at(event)
      })

      true
    else
      _ -> false
    end
  end

  defp prove(run, _attempt, %{"event" => "got", "text" => key} = event),
    do: mark(run, key, ~w(saved failed), state: "got", problem: nil, got_at: at(event))

  defp prove(run, _attempt, %{"event" => "answered", "text" => key} = event),
    do: mark(run, key, ["got"], state: "answered", answered_at: at(event))

  defp prove(_run, _attempt, _event), do: false

  defp mark(run, key, states, changes) do
    query =
      case Integer.parse(key) do
        {id, ""} -> from(m in of_run(run), where: m.id == ^id)
        _ -> from(m in of_run(run), where: m.key == ^key)
      end

    {count, _} = Repo.update_all(from(m in query, where: m.state in ^states), set: changes)
    count > 0
  end

  defp at(%{"at" => seconds}) when is_integer(seconds),
    do: DateTime.from_unix!(seconds * 1_000_000, :microsecond)

  defp at(_event), do: DateTime.utc_now()

  @doc """
  The messages that the session of an earlier attempt did not take, as a text for the first message of the
  next session at this step. Koba saves the step, so the page can name it. Nil when there is none.
  """
  def move(run, step) do
    late =
      Repo.all(
        from(m in of_run(run),
          where: m.state == "saved" and not is_nil(m.attempt_id),
          order_by: m.id
        )
      )

    if late != [] do
      ids = Enum.map(late, & &1.id)
      Repo.update_all(from(m in Message, where: m.id in ^ids), set: [moved_to: step])

      "These messages came for an earlier session of this ticket, and its agent did not get them. " <>
        "They are for you now:\n\n" <> Enum.map_join(late, "\n\n", &"#{who(&1)}:\n#{&1.text}")
    end
  end

  defp who(%{author: "owner"}), do: "The owner says"
  defp who(%{author: "program"}), do: "A program says. It is not the yes of the owner"
  defp who(_message), do: "Koba says"

  @doc "The messages of a run, the oldest first."
  def list(run), do: Repo.all(from(m in of_run(run), order_by: m.id))

  defp of_run(run), do: from(m in Message, where: m.run_id == ^run.id)

  @doc "The agent did not get this message."
  def failed(nil, _problem), do: :ok

  def failed(message, problem) do
    Repo.update_all(from(m in Message, where: m.id == ^message.id and m.state not in @arrived),
      set: [state: "failed", problem: problem]
    )

    :ok
  end

  @doc "The run ended, or its session did not start, so nobody gets the words that wait."
  def lost(run, problem) do
    Repo.update_all(from(m in of_run(run), where: m.state == "saved"),
      set: [state: "failed", problem: problem]
    )

    :ok
  end

  @doc """
  The agent took a message. `prompt` is the text of a new session of a step, and then each message in it
  arrived. Without it, these are the messages that wait. The newest one also counts after an error, because an
  answer of Koba can be late.
  """
  def got(run, prompt \\ nil) do
    messages = list(run)
    newest = List.last(messages)

    ids =
      for message <- messages,
          message.state not in @arrived,
          if(prompt,
            do: String.contains?(prompt, message.text),
            else: message.state == "saved" or message == newest
          ),
          do: message.id

    if ids != [],
      do:
        Repo.update_all(from(m in Message, where: m.id in ^ids),
          set: [state: "got", problem: nil, got_at: DateTime.utc_now()]
        )

    :ok
  end

  @doc "If a message waits for its agent."
  def waiting?(run), do: Repo.exists?(from(m in of_run(run), where: m.state not in @arrived))

  @doc "All words of a run that its agent did not get, for the form of a new start."
  def missing(run) do
    for(message <- list(run), message.state not in @arrived, uniq: true, do: message.text)
    |> Enum.join("\n\n")
  end

  @doc "The words that the agent did not get, for the text field, or an empty text."
  def words(run, messages) do
    case List.last(messages) do
      %{state: "failed", text: text} -> text
      # Koba ended before it could say more.
      %{state: "saved", text: text} when run.finished_at != nil -> text
      _ -> ""
    end
  end
end
