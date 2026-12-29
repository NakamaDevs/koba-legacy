defmodule Koba.Work.WorkloadSample do
  @moduledoc "What one ended attempt used: its time, memory and disk space. See `Koba.Work.Workload`."
  use Ecto.Schema

  schema "work_workload_samples" do
    field :step, :integer
    field :kind, :string
    field :seconds, :integer
    # MiB that were free at the start and not at the end. Nil is not known.
    field :memory, :integer
    field :disk, :integer
    field :processor, :integer
    field :at, :utc_datetime
  end
end
