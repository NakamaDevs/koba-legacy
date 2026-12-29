defmodule Koba.JidoFixture do
  @moduledoc """
  Failures of the ticket agents, for the tests of `docs/specs/k45-see-what-jido-does.md`. The triggers are in the
  transaction of the test, so they go away at its end. All texts are invented.
  """
  import ExUnit.Assertions
  import ExUnit.Callbacks

  alias Koba.Repo
  alias Koba.Tickets.{Activity, Store}

  @title "Invented private title"
  @password "inventedPassword1"
  @address "ecto://koba:inventedPassword1@db.example.test/koba"

  def title, do: @title
  def private, do: [@title, @password, "db.example.test"]

  @doc "Starts the agents and the memory of their failures, as the local Koba does."
  def start! do
    start_supervised!(Koba.Jido)
    start_supervised!(Activity)
  end

  def ticket(number, fields \\ %{}),
    do: Map.merge(%{"number" => number, "title" => @title, "state" => "ready"}, fields)

  def save(number, wait \\ 40_000),
    do: Store.save("example/repo", number, ticket(number, %{"at" => unique()}), wait)

  defp unique, do: System.unique_integer([:positive])

  @doc """
  The database refuses each `INSERT` or `UPDATE` of an agent, with a private text in its error. Jido does not know
  if such a write is there. With the code `undefined_table`, it knows that nothing was written.
  """
  def refuse!(operation, code \\ "raise_exception") do
    text = "#{@title} #{@password} #{@address}"
    trigger!(operation, "RAISE EXCEPTION '#{text}' USING ERRCODE = '#{code}';")
  end

  @doc "The database needs this time for each `INSERT` or `UPDATE` of an agent."
  def slow!(operation, seconds),
    do: trigger!(operation, "PERFORM pg_sleep(#{seconds}); RETURN NEW;")

  def accept!, do: Repo.query!("DROP TRIGGER invented ON jido_persistence_records")

  defp trigger!(operation, code) when operation in ~w(INSERT UPDATE) do
    Repo.query!("""
    CREATE OR REPLACE FUNCTION invented() RETURNS trigger LANGUAGE plpgsql AS
    $$ BEGIN #{code} END $$
    """)

    Repo.query!("""
    CREATE TRIGGER invented BEFORE #{operation} ON jido_persistence_records
    FOR EACH ROW EXECUTE FUNCTION invented()
    """)
  end

  @doc "What the page would show, after all messages until now."
  def activity do
    _ = :sys.get_state(Activity)
    Activity.read()
  end

  @doc "The agents wait for the read of a message, so this asks again until the function gives a good value."
  def eventually(function, tries \\ 200) do
    value = function.()

    cond do
      value ->
        value

      tries == 0 ->
        flunk("It did not come: #{inspect(activity())}")

      true ->
        Process.send_after(self(), :look_again, 25)
        assert_receive :look_again
        eventually(function, tries - 1)
    end
  end
end
