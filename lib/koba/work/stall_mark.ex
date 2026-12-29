defmodule Koba.Work.StallMark do
  @moduledoc "The time at which the owner said that a stall can stay. See `Koba.Work.Stalls`."
  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  schema "work_stall_marks" do
    field :kept_at, :utc_datetime
  end
end
