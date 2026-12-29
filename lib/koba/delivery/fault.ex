defmodule Koba.Delivery.Fault do
  @moduledoc "A fault that came after a release. See `Koba.Delivery.Quality`."
  use Ecto.Schema

  schema "release_faults" do
    field :repository, :string
    field :version, :string
    field :text, :string
    # The number of the ticket that caused it. Without it, the page says "not known".
    field :cause, :string
    # "form" of a person, "commit" for a revert, or "ticket" for a ticket with a label
    field :source, :string, default: "form"

    # The commit that a revert took back, or the number of the ticket. Koba counts each one one time.
    field :reference, :string
    field :found_at, :utc_datetime
  end
end
