defmodule Koba.Upkeep.Preview do
  @moduledoc """
  The changes that the task proposes for the board of one repository, and what the owner decided.

  `state` is `open` until the owner decides, then `running`, `done`, `stopped`, or `interrupted`. A preview without
  a run is `empty`, `replaced`, or `left_out`. `back` has the state of "Take back". `clicks` says what a person
  clicked, when, and from where.
  """
  use Ecto.Schema

  schema "board_previews" do
    field :repository, :string
    field :task_run_id, :integer
    field :state, :string
    field :back, :string
    field :rules, :map
    field :digest, :string
    field :counts, :map
    field :options, :map
    field :missing, {:array, :map}, default: []
    field :off_board, {:array, :integer}, default: []
    field :clicks, {:array, :map}, default: []
    field :error, :string
    field :created_at, :utc_datetime
    has_many :rows, Koba.Upkeep.Row, preload_order: [asc: :position]
  end
end
