defmodule Koba.Work.Setting do
  @moduledoc "The default place of an agent, and the folder of the repositories on each server."
  use Ecto.Schema

  schema "work_settings" do
    field :place, :string, default: "headless"
    field :server, :string
    field :folders, :map, default: %{}
    # The places for the heavy steps, and the load above which they wait. See `Koba.Work.Heavy`.
    field :heavy_steps, :integer, default: 2
    field :load_limit, :integer
  end
end
