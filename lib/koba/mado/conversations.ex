defmodule Koba.Mado.Conversations do
  @moduledoc """
  Keeps the conversations of the interface Mado in the database. So a conversation is there after a start
  of Koba, and on each device. See `docs/specs/k102-mado-a2ui.md`.
  """
  import Ecto.Query, only: [from: 2]

  alias Koba.Mado.{Conversation, Entry}
  alias Koba.Repo

  @topic "mado"
  @longest 4_000

  @doc "The process gets `:mado_changed`."
  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  defp broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :mado_changed)

  @doc "The newest conversations with their entries, the newest first."
  def list(limit \\ 20) do
    Repo.all(from(c in Conversation, order_by: [desc: c.changed_at, desc: c.id], limit: ^limit))
    |> Repo.preload(:entries)
  end

  @doc "One conversation with its entries, or nil. The ID can come from a client."
  def get(id) do
    with {:ok, id} <- Ecto.Type.cast(:id, id),
         %Conversation{} = conversation <- Repo.get(Conversation, id),
         do: Repo.preload(conversation, :entries),
         else: (_ -> nil)
  end

  @doc "The newest conversation of each ticket, as a map from `{repository, number}` to its ID."
  def by_ticket do
    from(c in Conversation,
      where: not is_nil(c.repository) and not is_nil(c.number),
      order_by: [asc: c.id],
      select: {c.repository, c.number, c.id}
    )
    |> Repo.all()
    |> Map.new(fn {repository, number, id} -> {{String.downcase(repository), number}, id} end)
  end

  @doc "A new conversation with the first words of the owner."
  def start(words) do
    now = DateTime.utc_now()
    title = String.slice(words, 0, 200)
    conversation = Repo.insert!(%Conversation{title: title, created_at: now, changed_at: now})
    add(conversation, "words", words)
  end

  @doc "Adds an entry. Gives the conversation with all its entries."
  def add(conversation, kind, text, data \\ %{}) do
    now = DateTime.utc_now()

    Repo.insert!(%Entry{
      conversation_id: conversation.id,
      kind: kind,
      text: String.slice(to_string(text), 0, @longest),
      data: data,
      at: now
    })

    Repo.update_all(from(c in Conversation, where: c.id == ^conversation.id),
      set: [changed_at: now]
    )

    broadcast()
    get(conversation.id)
  end

  @doc "Keeps the ticket, the run, or the plan of the work of a conversation."
  def link(conversation, fields) do
    fields = Enum.reject(fields, fn {_name, value} -> value == nil end)

    if fields != [],
      do: Repo.update_all(from(c in Conversation, where: c.id == ^conversation.id), set: fields)

    get(conversation.id)
  end

  @doc "Closes an open conversation with the last text. A second close changes nothing."
  def close(conversation, text) do
    query = from(c in Conversation, where: c.id == ^conversation.id and c.state == "open")

    case Repo.update_all(query, set: [state: "closed"]) do
      {1, _} -> add(conversation, "end", text)
      _ -> get(conversation.id)
    end
  end

  @doc "Opens a closed conversation again, because the owner wrote in it."
  def open(conversation) do
    Repo.update_all(from(c in Conversation, where: c.id == ^conversation.id),
      set: [state: "open"]
    )

    get(conversation.id)
  end

  @doc "The proposal or the candidates that wait for a press of the owner, or nil."
  def pending(conversation) do
    case List.last(conversation.entries) do
      %Entry{kind: kind} = entry when kind in ~w(proposal candidates) -> entry
      _ -> nil
    end
  end
end
