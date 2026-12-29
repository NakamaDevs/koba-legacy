defmodule Koba.Sandbox.Comparison do
  @moduledoc """
  One comparison of solutions for a ticket: the conditions, the candidates, and the result of each trial.
  See `Koba.Sandbox.Comparisons` and `docs/specs/k72-sandbox-comparison.md`.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "sandbox_comparisons" do
    field :repository, :string
    field :ticket, :string
    # "solutions" holds the engine fixed, and "engines" holds the patch fixed.
    field :mode, :string

    # "worktree" is a measured run on this computer. "synthetic" is a demonstration without a guest.
    field :engine, :string
    # The task of mise that is the test plan, or nil for the synthetic engine.
    field :task, :string
    # Terms of Erlang that Koba wrote. A saved result must be exactly what the plan made.
    field :spec, :binary
    field :candidates, :binary
    field :rows, :binary
    field :sources, :map, default: %{}
    # "planned", "running", "done", or "stopped"
    field :state, :string, default: "planned"
    field :message, :string
    # The candidate that the owner selected, and its difference from the control.
    field :selected, :string
    field :patch, :string
    field :retained, {:array, :map}, default: []
    field :recovered_bytes, :integer
    field :cleaned_at, :utc_datetime_usec
    field :started_at, :utc_datetime_usec
    field :changed_at, :utc_datetime_usec
    field :finished_at, :utc_datetime_usec
  end
end
