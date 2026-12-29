defmodule Koba.Demo.Video do
  @moduledoc """
  One demo video of one release of a repository, in one size. See `Koba.Demo`.

  A scene is a map with `kind` ("problem", "new", "result", or "name"), `text`, `page` (a name of
  `.koba/demo.json`, or nil), and `seconds`. A check is a map with `name`, `ok`, and `text`.
  """
  use Ecto.Schema

  schema "demo_videos" do
    field :repository, :string
    field :version, :string
    field :size, :string, default: "1:1"
    field :state, :string, default: "waits"
    field :reason, :string
    field :scenes, {:array, :map}, default: []
    field :checks, {:array, :map}, default: []
    field :file, :string
    field :seconds, :float
    field :width, :integer
    field :height, :integer
    field :cost, :float, default: 0.0
    field :made_at, :utc_datetime
    field :inserted_at, :utc_datetime
  end
end
