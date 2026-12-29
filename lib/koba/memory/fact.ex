defmodule Koba.Memory.Fact do
  @moduledoc "One short fact about one repository, with its source. See `Koba.Memory`."
  use Ecto.Schema

  schema "memory_facts" do
    field :repository, :string
    field :text, :string

    # "step" for the handoff of a step, "owner" for a fact that the owner wrote or corrected, or "api" for
    # a fact that a program with the key of the API corrected.
    field :source, :string
    field :trusted, :boolean, default: true
    field :run_id, :binary_id
    field :attempt_id, :binary_id
    # The ticket and the step of the source.
    field :number, :string
    field :step, :integer
    field :parts, {:array, :string}, default: []
    # "kept" or "deleted". A deleted fact stays, so that no step saves it again.
    field :state, :string, default: "kept"
    field :inserted_at, :utc_datetime
    field :updated_at, :utc_datetime
  end
end
