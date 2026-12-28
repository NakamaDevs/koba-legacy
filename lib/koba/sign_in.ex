defmodule Koba.SignIn do
  @moduledoc """
  The sessions of the owner on a server, and the list of the tries to sign in. See decisions 13 to 20 of
  `docs/specs/k36-sign-in-to-the-server.md`. `Koba.SignIn.Provider` asks the OpenID provider.

  The database has only hashes, times, and results.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Repo
  alias Koba.SignIn.{Session, Try}

  @cookie "__Host-koba"
  @hours 24
  # How long a start of a sign-in is good, in seconds.
  @start 600
  @shown 100
  # A page goes to the sign-in in this time, in milliseconds. Then its connection closes.
  @leave 500

  @doc "The name of the cookie with the identifier. A browser takes it only from this name of the server."
  def cookie, do: @cookie
  def seconds, do: @hours * 3600
  def start_seconds, do: @start

  # The sessions

  @doc "Opens a session, and gives its identifier for the cookie. Nothing else has it."
  def open(settings, now) do
    Repo.delete_all(from s in Session, where: s.ends_at <= ^now)
    id = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    Repo.insert!(%Session{
      id_hash: hash(id),
      settings_hash: settings_hash(settings),
      ends_at: DateTime.add(now, @hours, :hour)
    })

    id
  end

  @doc "The session with this identifier, or nil."
  def find(settings, id, now)

  def find(settings, id, now) when is_binary(id) and byte_size(id) == 43,
    do: find_hash(settings, hash(id), now)

  def find(_settings, _id, _now), do: nil

  @doc "The same with the hash, which a live page has."
  def find_hash(settings, hash, now) when is_binary(hash) do
    Repo.one(
      from s in Session,
        where:
          s.id_hash == ^hash and s.settings_hash == ^settings_hash(settings) and s.ends_at > ^now
    )
  end

  def find_hash(_settings, _hash, _now), do: nil

  @doc """
  Ends the session with this hash. Its pages get `:signed_out`. Their connections close a moment later, also
  when a page does not answer.
  """
  def close(hash) do
    Repo.delete_all(from s in Session, where: s.id_hash == ^hash)
    Phoenix.PubSub.broadcast(Koba.PubSub, pages(hash), :signed_out)
    message = %Phoenix.Socket.Broadcast{topic: topic(hash), event: "disconnect", payload: %{}}
    arguments = [Koba.PubSub, topic(hash), message]
    {:ok, _} = :timer.apply_after(@leave, Phoenix.PubSub, :broadcast, arguments)
    :ok
  end

  @doc "The calling page gets `:signed_out` at the end of the session."
  def subscribe(hash), do: Phoenix.PubSub.subscribe(Koba.PubSub, pages(hash))

  @doc "The name of the live connections of a session in Phoenix."
  def topic(hash), do: "sign_in:" <> hash
  defp pages(hash), do: "sign_in_pages:" <> hash

  defp hash(text), do: :sha256 |> :crypto.hash(text) |> Base.encode16(case: :lower)

  # With the key of the server, nobody can find the subject from the database. A new key ends all sessions.
  defp settings_hash(settings) do
    text = Jason.encode!([settings.issuer, settings.client_id, settings.subject])

    :hmac
    |> :crypto.mac(:sha256, KobaWeb.Endpoint.config(:secret_key_base), text)
    |> Base.encode16(case: :lower)
  end

  # The tries

  @doc """
  Adds a try before the first question to the provider. Gives `:used` when this start had an answer before.
  A try without an end is a refused one.
  """
  def claim(start, now) do
    row = %{start_hash: hash(start), result: "refused", at: now}

    case Repo.insert_all(Try, [row], on_conflict: :nothing, returning: [:id]) do
      {1, [%{id: id}]} -> {:ok, id}
      {0, _} -> :used
    end
  end

  @doc "Saves the result, and removes the old tries."
  def finish(id, result, now) do
    Repo.update_all(from(t in Try, where: t.id == ^id), set: [result: result])
    keep = Enum.map(newest(), & &1.id)
    # Without its row, a start could work again.
    limit = DateTime.add(now, -@start)
    Repo.delete_all(from t in Try, where: t.id not in ^keep and t.at < ^limit)
    :ok
  end

  @doc "The newest 100 good tries and the newest 100 other ones, the newest first."
  def list, do: for(try <- newest(), do: Map.take(try, [:at, :result]))

  defp newest do
    tries = from t in Try, order_by: [desc: t.at, desc: t.id], limit: @shown
    good = Repo.all(from t in tries, where: t.result == "signed_in")
    other = Repo.all(from t in tries, where: t.result != "signed_in")

    Enum.sort_by(good ++ other, &{&1.at, &1.id}, fn {a, m}, {b, n} ->
      case DateTime.compare(a, b) do
        :eq -> m >= n
        order -> order == :gt
      end
    end)
  end
end
