defmodule Koba.Releases.Setting do
  @moduledoc "If Koba releases the finished work of a repository by itself. Without a row, it never does."
  use Ecto.Schema

  # The name in small letters.
  @primary_key {:repository, :string, autogenerate: false}
  schema "release_settings" do
    field :automatic, :boolean, default: false
    # Why Koba adds no release now, although the owner selected it.
    field :problem, :string
  end
end
