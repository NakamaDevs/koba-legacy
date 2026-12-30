defmodule Koba.Outbox.Queue do
  @moduledoc """
  The durable queue of the real writes: a write to GitHub or Linear, and a push. Local work goes on while the
  destination does not answer, and the write goes out later. See `docs/specs/k74-local-outbox.md`.

  The rules of `Koba.Outbox` apply:

  - Each write has a stable key, so the same request is one entry.
  - Koba first reads the destination. A write that is already there is delivered, and nothing goes out.
  - After a lost answer, the entry is `claimed`, and the next pass reads the destination before a second send.
  - The number of sends has a limit. Then the entry is `blocked`, and the page says why.
  - A destination that changed in another way is a `conflict`. Koba never overwrites it. For this, each
    entry keeps the state that the destination had (`expected`), and a send goes out only while the destination
    still has it.
  - Each entry has a revision: 1 for the first request, and one more for each new request with the same key.
  - A request or an entry in the queue is never a success. Only `delivered` is.
  """

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Koba.Outbox.Write
  alias Koba.Repo

  @topic "outbox"
  # Sends for one entry. A look at the destination comes before each one.
  @sends 5
  # Minutes before the next try, by the number of sends so far.
  @waits [1, 5, 15, 60, 240]
  # A claim without an answer is stuck after this time, and the next pass reads the destination.
  @stuck 120
  # An entry that waits for something outside, such as a release, ends after these days.
  @days 14

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  defp broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :outbox)

  @doc """
  Adds a write, or gives the entry that has this key. `fields` has `key`, `kind`, `repository`, `action`, and
  when they exist `ticket`, `payload`, `expected`, and `run_id`. An entry that ended can go out again with a
  new request.
  """
  def add(fields) do
    now = DateTime.utc_now(:second)
    fields = Map.new(fields)
    {again?, fields} = Map.pop(fields, :again, false)
    write = struct!(Write, Map.merge(%{next_at: now, payload: %{}, expected: %{}}, fields))

    case Repo.get_by(Write, key: write.key) do
      nil ->
        {:ok, write} = Repo.insert(write, on_conflict: :nothing, conflict_target: :key)
        broadcast()
        {:ok, Repo.get_by(Write, key: write.key) || write}

      %Write{state: state} = old when state in ~w(delivered ended conflict blocked) ->
        if again? do
          {:ok,
           save(old,
             state: "pending",
             reason: nil,
             attempts: 0,
             result: nil,
             delivered_at: nil,
             next_at: now,
             payload: write.payload,
             expected: write.expected,
             revision: old.revision + 1,
             run_id: write.run_id
           )}
        else
          {:ok, old}
        end

      old ->
        {:ok, old}
    end
  end

  def get(id), do: Repo.get(Write, id)
  def by_key(key), do: Repo.get_by(Write, key: key)

  @doc "The entries of a ticket, the oldest first."
  def of(repository, ticket) do
    Repo.all(
      from w in Write,
        where: w.repository == ^repository and w.ticket == ^to_string(ticket),
        order_by: w.id
    )
  end

  @doc "The newest entries first. `states` selects, and an empty list is all."
  def list(states \\ [], limit \\ 200) do
    query = from w in Write, order_by: [desc: w.id], limit: ^limit
    query = if states == [], do: query, else: from(w in query, where: w.state in ^states)
    Repo.all(query)
  end

  @doc """
  The numbers for a page: `pending` (with the claimed ones), `blocked` (with the conflicts), `delivered`, and
  the oldest entry that is not delivered, or nil.
  """
  def summary do
    counts =
      Repo.all(from w in Write, group_by: w.state, select: {w.state, count(w.id)}) |> Map.new()

    oldest =
      Repo.one(
        from w in Write,
          where: w.state in ~w(pending claimed),
          order_by: w.inserted_at,
          limit: 1
      )

    %{
      pending: (counts["pending"] || 0) + (counts["claimed"] || 0),
      claimed: counts["claimed"] || 0,
      blocked: (counts["blocked"] || 0) + (counts["conflict"] || 0),
      conflict: counts["conflict"] || 0,
      delivered: counts["delivered"] || 0,
      ended: counts["ended"] || 0,
      oldest: oldest
    }
  end

  @doc "Ends an entry that is stuck in `claimed`, or one that waits. Koba then sends it no more."
  def finish(id, reason \\ "The owner ended this entry.") do
    case get(id) do
      %Write{state: state} = write when state in ~w(claimed pending blocked conflict) ->
        {:ok, save(write, state: "ended", reason: reason)}

      %Write{} ->
        {:error, "This entry is already at its end."}

      nil ->
        {:error, "Koba does not know this entry."}
    end
  end

  @doc """
  Puts a blocked entry or a conflict back in the queue, after the owner corrected the cause. The owner
  accepts what the destination has now, so the next read of the destination gives the new expected state.
  """
  def again(id) do
    case get(id) do
      %Write{state: state} = write when state in ~w(blocked conflict ended) ->
        now = DateTime.utc_now(:second)

        {:ok,
         save(write,
           state: "pending",
           reason: nil,
           attempts: 0,
           next_at: now,
           expected: %{},
           revision: write.revision + 1
         )}

      %Write{} ->
        {:error, "This entry is not blocked."}

      nil ->
        {:error, "Koba does not know this entry."}
    end
  end

  @doc "One pass: each entry whose time came goes one step. Gives the number of entries that it looked at."
  def drain(now \\ DateTime.utc_now(:second)) do
    stuck = DateTime.add(now, -@stuck, :second)

    due =
      Repo.all(
        from w in Write,
          where:
            (w.state == "pending" and w.next_at <= ^now) or
              (w.state == "claimed" and w.claimed_at <= ^stuck),
          order_by: w.id,
          limit: 50
      )

    Enum.each(due, &advance(&1, now))
    length(due)
  end

  @doc "One step of one entry, now. For the start of a run, so that the tracker changes at once."
  def advance(%Write{} = write, now \\ DateTime.utc_now(:second)) do
    adapter = adapter(write.kind)

    # The destination first: after a lost answer, only it knows if the write is there.
    case safely(fn -> adapter.lookup(write) end) do
      {:done, result} ->
        delivered(write, result, now)

      {:conflict, text} ->
        save(write, state: "conflict", reason: text)

      {:wait, text} ->
        wait(write, text, now)

      {:unavailable, text} ->
        later(write, text, now, write.attempts)

      {:blocked, text} ->
        save(write, state: "blocked", reason: text)

      # The adapter read the destination, and sends nothing. The entry keeps what the adapter read.
      {:done, result, observed} ->
        write |> expect(observed) |> delivered(result, now)

      {:conflict, text, observed} ->
        write |> expect(observed) |> save(state: "conflict", reason: text)

      {:blocked, text, observed} ->
        write |> expect(observed) |> save(state: "blocked", reason: text)

      :missing ->
        send_once(write, adapter, now)

      # The destination does not have the write, and this is its state now.
      {:missing, observed} ->
        write |> expect(observed) |> send_once(adapter, now)
    end
  end

  # The first read of the destination gives the expected state of an entry that has none. The adapter
  # compares it with the destination before each send.
  defp expect(%Write{expected: expected} = write, observed)
       when expected == %{} and is_map(observed) and observed != %{},
       do: save(write, expected: observed)

  defp expect(write, _observed), do: write

  defp send_once(%Write{attempts: attempts} = write, _adapter, _now) when attempts >= @sends,
    do: save(write, state: "blocked", reason: "Koba sent it #{attempts} times without a result.")

  defp send_once(write, adapter, now) do
    claim = save(write, state: "claimed", claimed_at: now, attempts: write.attempts + 1)

    case safely(fn -> adapter.deliver(claim) end) do
      {:ok, result} -> delivered(claim, Map.put(result || %{}, "sent", true), now)
      {:conflict, text} -> save(claim, state: "conflict", reason: text)
      {:blocked, text} -> save(claim, state: "blocked", reason: text)
      {:wait, text} -> wait(claim, text, now, write.attempts)
      # Nobody knows if the destination has it. The entry stays claimed, and the next pass reads first.
      {:lost, text} -> save(claim, reason: text, next_at: next(now, claim.attempts))
      {:unavailable, text} -> later(claim, text, now, claim.attempts)
    end
  end

  defp delivered(write, result, now),
    do: save(write, state: "delivered", reason: nil, result: result || %{}, delivered_at: now)

  defp later(write, text, now, attempts),
    do: save(write, state: "pending", reason: text, next_at: next(now, attempts))

  # Something outside must come first, for example a release. It is not a send.
  defp wait(write, text, now, attempts \\ nil) do
    attempts = attempts || write.attempts

    if DateTime.diff(now, write.inserted_at || now, :day) >= @days do
      save(write, state: "blocked", reason: "#{text} Koba waited #{@days} days.")
    else
      save(write, state: "pending", reason: text, attempts: attempts, next_at: next(now, 2))
    end
  end

  defp next(now, attempts) do
    minutes = Enum.at(@waits, min(attempts, length(@waits) - 1))
    DateTime.add(now, minutes * 60, :second)
  end

  # An adapter that fails must not stop the other entries.
  defp safely(step) do
    step.()
  rescue
    error ->
      Logger.warning("a write of the outbox failed: #{Exception.message(error)}")
      {:unavailable, "Koba had an error: #{Exception.message(error) |> String.slice(0, 200)}"}
  catch
    :exit, _reason -> {:unavailable, "The program did not answer."}
  end

  defp adapter("tracker"), do: Application.get_env(:koba, :outbox_tracker, Koba.Outbox.Tracker)
  defp adapter("git"), do: Application.get_env(:koba, :outbox_git, Koba.Outbox.Git)

  defp save(write, changes) do
    write = write |> Ecto.Changeset.change(changes) |> Repo.update!()
    broadcast()
    write
  end

  @doc "The words of a state for a page."
  def words("pending"), do: "Waits"
  def words("claimed"), do: "Sent, no answer yet"
  def words("blocked"), do: "Blocked"
  def words("conflict"), do: "Conflict"
  def words("delivered"), do: "Delivered"
  def words("ended"), do: "Ended by the owner"
end
