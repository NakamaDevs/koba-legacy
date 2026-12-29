defmodule Koba.Computers do
  @moduledoc """
  The other computers, their keys, and their last state. See `docs/specs/k34-many-computers.md`.

  The database has only the hash of a code and of a key. `Koba.Computers.Connections` knows which
  computer is connected now.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Computers.{Code, Computer, Message, NewCode, State}
  alias Koba.Repo

  @topic "computers"
  @seconds 600

  @doc "The page gets `:computers_changed`, and `{:computer_refused, id, reason}`."
  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)

  def broadcast(message), do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, message)

  @doc "All computers with their state, by name."
  def list,
    do: Repo.all(from c in Computer, order_by: fragment("lower(?)", c.name), preload: :state)

  @doc "One computer with its state, or nil. The identifier can come from an address."
  def get(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Computer |> Repo.get(id) |> Repo.preload(:state)
      :error -> nil
    end
  end

  @doc "The hash of a code or a key, as the server keeps it."
  def hash(secret), do: :sha256 |> :crypto.hash(secret) |> Base.encode16(case: :lower)

  # Add

  @doc """
  Makes a code for a new computer, and ends the code before it. Gives the code one time, because the
  database has only its hash.
  """
  def new_code(name, now) do
    name = String.trim(name)

    cond do
      name == "" or not Message.text?(name, 40) ->
        {:error, "Write a name with 1 to 40 characters"}

      Repo.exists?(from c in Computer, where: fragment("lower(?) = lower(?)", c.name, ^name)) ->
        {:error, "Another computer has this name"}

      true ->
        text = Base.encode32(:crypto.strong_rand_bytes(10))
        expires_at = DateTime.add(now, @seconds)
        code = %Code{id: 1, name: name, code_hash: hash(text), expires_at: expires_at}
        Repo.insert!(code, on_conflict: :replace_all, conflict_target: :id)
        parts = for <<part::binary-4 <- text>>, do: part
        {:ok, %NewCode{name: name, text: Enum.join(parts, "-"), expires_at: expires_at}}
    end
  end

  @doc "If this is the hash of a code that can add a computer now."
  def code?(hash, now),
    do: Repo.exists?(from c in Code, where: c.code_hash == ^hash and c.expires_at > ^now)

  @doc """
  Adds the computer of a code. The same statement finds and deletes the code, so only one of two
  connectors gets it.
  """
  def add(code_hash, key_hash, now) do
    code =
      from c in Code, where: c.code_hash == ^code_hash and c.expires_at > ^now, select: c.name

    result =
      Repo.transaction(fn ->
        with {1, [name]} <- Repo.delete_all(code),
             {:ok, %{id: id}} <- insert(%Computer{name: name, key_hash: key_hash}) do
          id
        else
          _ -> Repo.rollback(:refused)
        end
      end)

    with {:ok, _id} <- result, do: broadcast(:computers_changed)
    result
  end

  # A name or a key that is there already gives an error.
  defp insert(computer) do
    computer
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint(:name, name: :computers_name_index)
    |> Ecto.Changeset.unique_constraint(:key_hash)
    |> Repo.insert()
  end

  @doc "The identifier of the computer with this key, or nil."
  def by_key(key), do: Repo.one(from c in Computer, where: c.key_hash == ^hash(key), select: c.id)

  # Remove

  @doc """
  Deletes the computer, the hash of its key, and its state, and closes its connection. The row goes
  first: a connection that starts now finds no computer at its join.
  """
  def remove(id) do
    Repo.delete_all(from c in Computer, where: c.id == ^id)
    message = %Phoenix.Socket.Broadcast{topic: topic(id), event: "disconnect", payload: %{}}
    Phoenix.PubSub.broadcast(Koba.PubSub, topic(id), message)
    broadcast(:computers_changed)
    Koba.Notices.computer_removed(id)
  end

  @doc "The name of the socket of a computer in Phoenix."
  def topic(id), do: "computer:" <> id

  # State

  @doc "Saves a state that `Koba.Computers.Message` checked. Gives `:gone` for a removed computer."
  def save_state(id, state, now) do
    locked(id, now, fn ->
      clones = Enum.map(state.clones, &read_at(&1, now))

      state = %State{
        computer_id: id,
        version: state.version,
        rex: state.rex,
        clones: clones,
        read_at: now
      }

      Repo.insert!(state, on_conflict: :replace_all, conflict_target: :computer_id)
    end)
  end

  @doc """
  The same for one clone. Without a complete state, there is nothing that it can change. Gives `:refused`
  when the state would then be larger than a complete state can be.
  """
  def save_folder(id, clone, now) do
    locked(id, now, fn ->
      if state = Repo.get(State, id) do
        clones = replace(state.clones, read_at(clone, now))

        # The computer does not send `read_at`, so it does not count.
        if clones |> Enum.map(&Map.delete(&1, "read_at")) |> Message.fits?(),
          do: state |> Ecto.Changeset.change(clones: clones) |> Repo.update!(),
          else: :refused
      end
    end)
  end

  # The clones have the order of the search, so a clone stays at its place. A new one comes last.
  defp replace(clones, %{"folder" => folder} = clone) do
    case Enum.find_index(clones, &(&1["folder"] == folder)) do
      nil -> clones ++ [clone]
      index -> List.replace_at(clones, index, clone)
    end
  end

  defp read_at(clone, now), do: Map.put(clone, "read_at", DateTime.to_iso8601(now))

  @doc "Saves that the computer is, or was, connected at this time."
  def seen(id, now),
    do: Repo.update_all(from(c in Computer, where: c.id == ^id), set: [last_seen_at: now])

  # The lock stops a removal, and a second message, until this one is saved.
  defp locked(id, now, function) do
    {:ok, result} =
      Repo.transaction(fn ->
        if Repo.one(from c in Computer, where: c.id == ^id, select: c.id, lock: "FOR UPDATE") do
          with result when result != :refused <- function.() do
            seen(id, now)
            :ok
          end
        else
          :gone
        end
      end)

    if result == :ok, do: broadcast(:computers_changed)
    result
  end
end
