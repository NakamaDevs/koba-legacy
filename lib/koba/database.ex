defmodule Koba.Database do
  @moduledoc """
  What Koba does when the database does not answer: it says so in the log, waits, and tries again.
  See `docs/specs/k46-stay-up-on-a-busy-computer.md`.
  """

  require Logger

  # Milliseconds: the first and the longest wait.
  @waits {1_000, 30_000}
  # The server stops, starts, or has no place. All other errors of PostgreSQL are errors of Koba.
  @codes ~w(admin_shutdown crash_shutdown cannot_connect_now too_many_connections query_canceled
            connection_exception connection_does_not_exist connection_failure)a

  @doc "The errors of PostgreSQL that say that it does not answer."
  def codes, do: @codes

  @doc "The text for a person who asks something in an outage."
  def text, do: "The database does not answer now. Try again in a minute."

  @doc "If this error only says that the database does not answer."
  def outage?(%DBConnection.ConnectionError{}), do: true
  def outage?(%Postgrex.Error{postgres: %{code: code}}), do: code in @codes
  def outage?(%RuntimeError{message: "could not lookup Ecto repo" <> _}), do: true
  def outage?(_error), do: false

  @doc "Gives `{:ok, value}`, or `{:error, :outage}` and a line in the log. Another error stays an error."
  def attempt(work) do
    {:ok, work.()}
  rescue
    error ->
      if outage?(error) do
        # The text of the error can have the address of the server.
        Logger.warning("The database does not answer (#{name(error)}). Koba tries again later.")
        {:error, :outage}
      else
        reraise error, __STACKTRACE__
      end
  end

  @doc "Does the work again until the database answers. Only for a process that nobody waits for."
  def wait(work, wait \\ first()) do
    case attempt(work) do
      {:ok, value} ->
        value

      {:error, :outage} ->
        Process.sleep(wait)
        wait(work, longer(wait))
    end
  end

  @doc "The first wait between two tries, in milliseconds."
  def first, do: elem(waits(), 0)

  @doc "The wait after this one."
  def longer(wait), do: min(wait * 2, elem(waits(), 1))

  @doc "Keeps for the pages if the database answers."
  def answers(answers?), do: Application.put_env(:koba, :database_down, not answers?)
  def down?, do: Application.get_env(:koba, :database_down, false)

  defp waits, do: Application.get_env(:koba, :database_waits, @waits)
  defp name(error), do: inspect(error.__struct__)
end
