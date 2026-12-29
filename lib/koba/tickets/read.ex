defmodule Koba.Tickets.Read do
  @moduledoc """
  The last read of one ticket, from "Read now" or from the look when its page opens. A failed read changes only
  `tried_at` and `problem`. See `docs/specs/k90-one-true-state.md`.
  """
  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Koba.Repo

  schema "ticket_reads" do
    # In lower case.
    field :repository, :string
    # A text, also for GitHub.
    field :number, :string
    field :tried_at, :utc_datetime_usec
    # Why the last read failed, or nil.
    field :problem, :string

    # When the last good read started, the map from `Koba.Tickets.Store.dump/2`, and when the ticket closed.
    field :started_at, :utc_datetime_usec
    field :ticket, :map
    field :closed_at, :utc_datetime
  end

  @doc "All good reads."
  def good, do: Repo.all(from(r in __MODULE__, where: not is_nil(r.started_at), order_by: r.id))

  @doc "The same for one repository."
  def good(repository) do
    Repo.all(
      from(r in __MODULE__,
        where: not is_nil(r.started_at) and r.repository == ^String.downcase(repository),
        order_by: r.id
      )
    )
  end

  def get(repository, number),
    do:
      Repo.get_by(__MODULE__, repository: String.downcase(repository), number: to_string(number))

  @doc "Saves these fields of a ticket, and leaves the other ones."
  def save(repository, number, fields) do
    struct!(
      __MODULE__,
      [repository: String.downcase(repository), number: to_string(number)] ++ fields
    )
    |> Repo.insert!(
      on_conflict: {:replace, Keyword.keys(fields)},
      conflict_target: [:repository, :number]
    )
  end

  @doc """
  If this read started after a read of all tickets. An older read of all has only the time of its end, and nil is
  no read.
  """
  def newer?(_read, nil), do: true
  def newer?(read, since), do: DateTime.after?(read.started_at, since)
end
