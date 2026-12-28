defmodule Koba.ComputersTest do
  @moduledoc "The code, the key, and the state in the database. See `docs/specs/k34-many-computers.md`."
  # Not async: two processes add a computer at the same time.
  use Koba.DataCase, async: false

  alias Koba.Computers
  alias Koba.Computers.{Code, Computer, Message, State}

  @now ~U[2026-12-27 14:00:00.000000Z]
  @state %{version: "0.26.0", rex: "works", clones: []}

  defp key, do: Koba.PrivateFile.random()
  defp secret(code), do: String.replace(code.text, "-", "")
  defp code!(name, now \\ @now), do: with({:ok, code} <- Computers.new_code(name, now), do: code)

  defp add(code, key, now \\ @now),
    do: Computers.add(Computers.hash(secret(code)), Computers.hash(key), now)

  defp added!(name) do
    key = key()
    {:ok, id} = add(code!(name), key)
    {id, key}
  end

  test "K34-AC2 two connectors with one code add exactly one computer" do
    code = code!("laptop")
    assert code.text =~ ~r/\A[A-Z2-7]{4}(-[A-Z2-7]{4}){3}\z/

    results =
      1..8
      |> Task.async_stream(fn _ -> add(code, key()) end, max_concurrency: 8)
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &match?({:ok, _id}, &1)) == 1
    assert Enum.count(results, &(&1 == {:error, :refused})) == 7
    assert [%{name: "laptop"}] = Computers.list()
    assert add(code, key()) == {:error, :refused}
  end

  test "K34-AC2 a code works for 10 minutes, and only until a newer code" do
    code = code!("laptop")
    late = DateTime.add(@now, 600)
    refute Computers.code?(Computers.hash(secret(code)), late)
    assert add(code, key(), late) == {:error, :refused}

    assert Computers.code?(Computers.hash(secret(code)), DateTime.add(@now, 599))
    newer = code!("desktop")
    refute Computers.code?(Computers.hash(secret(code)), @now)
    assert add(code, key()) == {:error, :refused}
    assert Computers.list() == []

    assert {:ok, _id} = add(newer, key(), DateTime.add(@now, 599))
    assert [%{name: "desktop"}] = Computers.list()
  end

  test "a name has 1 to 40 characters, and no other computer has it" do
    added!("Laptop")
    assert {:error, "Another computer" <> _} = Computers.new_code(" laptop ", @now)

    for name <- ["", "  ", String.duplicate("a", 41), "a\nb"],
        do: assert({:error, "Write a name" <> _} = Computers.new_code(name, @now))

    assert {:ok, %{name: "<b>x</b>"}} = Computers.new_code("<b>x</b>", @now)
  end

  test "K34-AC3 K34-AC10 the database has only hashes" do
    code = code!("waiting")
    {first, first_key} = added!("one")
    {second, second_key} = added!("two")
    assert first != second and first_key != second_key
    assert Computers.by_key(first_key) == first
    assert Computers.by_key(second_key) == second
    assert Computers.by_key(key()) == nil

    waiting = code!("three")
    everything = inspect({Repo.all(Computer), Repo.all(Code), Repo.all(State)}, limit: :infinity)

    for secret <- [first_key, second_key, code.text, secret(code), waiting.text, secret(waiting)],
        do: refute(everything =~ secret)

    assert everything =~ Computers.hash(first_key)
  end

  test "K34-AC4 a removed computer has no key and no state, and saves nothing" do
    {id, key} = added!("one")
    {other, _key} = added!("two")
    Phoenix.PubSub.subscribe(Koba.PubSub, Computers.topic(id))
    Computers.subscribe()
    assert Computers.save_state(id, @state, @now) == :ok
    assert_receive :computers_changed

    Computers.remove(id)
    assert_receive %{event: "disconnect"}
    assert_receive :computers_changed
    assert Computers.by_key(key) == nil and Computers.get(id) == nil
    assert Repo.aggregate(State, :count) == 0
    assert Computers.save_state(id, @state, @now) == :gone
    assert Computers.save_folder(id, %{"folder" => "work/app"}, @now) == :gone
    assert [%{id: ^other}] = Computers.list()

    # The owner can add it again.
    assert {:ok, _id} = add(code!("one"), key)
  end

  test "K34-AC14 a state is the state of one computer, and a clone replaces only itself" do
    {one, _key} = added!("one")
    {two, _key} = added!("two")
    clones = for name <- ~w(work/a work/b), do: %{"folder" => name, "changes" => 0}
    :ok = Computers.save_state(one, %{@state | clones: clones}, @now)
    :ok = Computers.save_state(two, @state, @now)

    later = DateTime.add(@now, 60)
    :ok = Computers.save_folder(one, %{"folder" => "work/a", "changes" => 3}, later)

    assert [%{"changes" => 3, "read_at" => new}, %{"changes" => 0, "read_at" => old}] =
             Computers.get(one).state.clones

    assert new > old
    assert Computers.get(one).last_seen_at == later
    assert Computers.get(two).state.clones == []
    assert Computers.get("not-an-id") == nil
  end

  test "K34-AC14 a clone that Koba reads again stays at its place" do
    {id, _key} = added!("one")
    # The order of the search is not the order of the full names.
    names = ~w(work/app work/app/library work/app-web alpha/z)
    clones = for name <- names, do: %{"folder" => name, "changes" => 0}
    :ok = Computers.save_state(id, %{@state | clones: clones}, @now)
    saved = fn -> for c <- Computers.get(id).state.clones, do: {c["folder"], c["changes"]} end

    for name <- names do
      :ok = Computers.save_folder(id, %{"folder" => name, "changes" => 3}, @now)
      assert Enum.map(saved.(), &elem(&1, 0)) == names
    end

    assert Enum.all?(saved.(), &(elem(&1, 1) == 3))

    # A clone that is new comes after the others, until the next complete state.
    :ok = Computers.save_folder(id, %{"folder" => "work/a", "changes" => 1}, @now)
    assert List.last(saved.()) == {"work/a", 1}
  end

  test "K34-AC14 single clones cannot make a state larger than one message" do
    {id, _key} = added!("one")
    clones = for number <- 1..2_000, do: %{"folder" => "work/#{number}", "changes" => 0}
    :ok = Computers.save_state(id, %{@state | clones: clones}, @now)
    before = Computers.get(id)
    later = DateTime.add(@now, 60)

    # One more clone, and a known one that is too long together with the others.
    long = String.duplicate("a", Message.longest_from_computer() - 50_000)

    for clone <- [%{"folder" => "work/new"}, %{"folder" => "work/1", "branch" => long}] do
      assert Computers.save_folder(id, clone, later) == :refused
      assert Computers.get(id) == before
    end

    assert Computers.save_folder(id, %{"folder" => "work/1", "changes" => 3}, later) == :ok
    assert length(Computers.get(id).state.clones) == 2_000
  end
end
