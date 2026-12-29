defmodule Koba.ReleaseHistory.Release do
  @moduledoc """
  One release of a repository, as GitHub or a tag shows it, with the changes since the release before. The row with
  the tag "" has the work on the default branch that waits for a release. See `Koba.ReleaseHistory`.

  A ticket is a map with `number`, `title`, `url`, `kind` ("new", "fixed", or "other"), `area`, `pulls`, and
  `titles`. A pull request has `number`, `title`, `url`, and `tickets`. Another change has `commit`, `title`, `kind`,
  `area`, and `pull`.
  """
  use Ecto.Schema

  schema "release_history" do
    field :repository, :string
    field :tag, :string
    field :name, :string
    field :url, :string
    # "release" of GitHub, "tag", or "waits"
    field :source, :string
    field :commit, :string
    field :previous, :string
    field :published_at, :utc_datetime
    field :tickets, {:array, :map}, default: []
    field :pulls, {:array, :map}, default: []
    field :other, {:array, :map}, default: []
    field :incomplete, {:array, :string}, default: []
    field :read_at, :utc_datetime
  end
end
