defmodule Koba.SignInTest do
  @moduledoc "The sessions and the list of `docs/specs/k36-sign-in-to-the-server.md`."
  use Koba.DataCase, async: false

  import Koba.ServerFixture, only: [settings: 0, settings: 1]

  alias Koba.SignIn

  @now ~U[2026-12-28 10:00:00.000000Z]

  defp later(seconds), do: DateTime.add(@now, seconds)

  test "K36-AC8 a session ends after 24 hours, also when it is used" do
    id = SignIn.open(settings(), @now)
    assert %{ends_at: ends_at} = SignIn.find(settings(), id, @now)
    assert ends_at == later(86_400)
    assert SignIn.find(settings(), id, later(43_200)).ends_at == ends_at
    assert SignIn.find(settings(), id, later(86_399))
    refute SignIn.find(settings(), id, later(86_400))

    # The next sign-in removes the old row.
    SignIn.open(settings(), later(86_400))
    assert Repo.aggregate(SignIn.Session, :count) == 1
  end

  test "K36-AC8 another issuer, client, or subject ends the sessions" do
    id = SignIn.open(settings(), @now)

    for change <- [
          [issuer: "https://other.example.test"],
          [client_id: "other"],
          [subject: "other"],
          # The three texts cannot move into each other.
          [client_id: "invented-clientinvented", subject: "-owner"]
        ],
        do: refute(SignIn.find(settings(change), id, @now))

    assert SignIn.find(settings(client_secret: "new"), id, @now)
  end

  test "a new SECRET_KEY_BASE ends all sessions" do
    id = SignIn.open(settings(), @now)
    config = Application.fetch_env!(:koba, KobaWeb.Endpoint)
    change = &KobaWeb.Endpoint.config_change([{KobaWeb.Endpoint, &1}], [])
    on_exit(fn -> change.(config) end)
    change.(Keyword.put(config, :secret_key_base, String.duplicate("a", 64)))
    refute SignIn.find(settings(), id, @now)
  end

  test "K36-AC7 a session ends alone, and tells its pages" do
    one = SignIn.open(settings(), @now)
    two = SignIn.open(settings(), @now)
    %{id_hash: hash} = SignIn.find(settings(), one, @now)
    SignIn.subscribe(hash)
    KobaWeb.Endpoint.subscribe(SignIn.topic(hash))
    :ok = SignIn.close(hash)
    assert_receive :signed_out
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 1_000
    refute SignIn.find(settings(), one, @now)
    assert SignIn.find(settings(), two, @now)
  end

  test "K36-AC1 a text that is not a session gives nothing" do
    SignIn.open(settings(), @now)

    for wrong <- [
          nil,
          "",
          "a",
          String.duplicate("a", 43),
          String.duplicate("a", 100_000),
          <<255>>
        ],
        do: refute(SignIn.find(settings(), wrong, @now))
  end

  test "K36-AC6 one start is good for one answer, also for two at the same time" do
    results =
      1..5
      |> Enum.map(fn _ -> Task.async(fn -> SignIn.claim("start", @now) end) end)
      |> Task.await_many()

    assert [{:ok, _}] = Enum.reject(results, &(&1 == :used))
    assert SignIn.claim("start", later(600)) == :used
  end

  test "K36-AC10 wrong tries do not push out a good one" do
    try!("good", "signed_in", @now)
    for n <- 1..150, do: try!("wrong #{n}", "no_access", later(n))
    list = SignIn.list()
    assert length(list) == 101
    assert List.last(list) == %{at: @now, result: "signed_in", way: "service"}
    assert hd(list) == %{at: later(150), result: "no_access", way: "service"}
    assert Enum.sort_by(list, & &1.at, {:desc, DateTime}) == list

    # A row of the last 10 minutes stays, because its start must not work again.
    assert Repo.aggregate(SignIn.Try, :count) == 151
    assert SignIn.claim("wrong 1", later(151)) == :used
    try!("later", "refused", later(1_000))
    assert Repo.aggregate(SignIn.Try, :count) == 101
    assert length(SignIn.list()) == 101
  end

  test "K36-AC10 a try that ended with an error is a refused one" do
    {:ok, _} = SignIn.claim("start", @now)
    assert SignIn.list() == [%{at: @now, result: "refused", way: "service"}]
  end

  defp try!(start, result, at) do
    {:ok, try} = SignIn.claim(start, at)
    :ok = SignIn.finish(try, result, at)
  end

  test "K36-AC18 the database has no identifier, no start, and no subject" do
    id = SignIn.open(settings(), @now)
    try!("a secret start", "signed_in", @now)

    for table <- ~w(sign_in_sessions sign_ins) do
      %{rows: rows} = Repo.query!("select t::text from #{table} t")
      text = inspect(rows, limit: :infinity)
      assert rows != []

      for secret <- [id, "a secret start", settings().subject, settings().issuer],
          do: refute(text =~ secret)
    end
  end
end
