defmodule Koba.Notices.Project do
  @moduledoc "A repository whose questions go to Discord. Without a row, nothing goes there."
  use Ecto.Schema

  schema "notice_projects" do
    # In lower case.
    field :repository, :string
    field :changed_at, :utc_datetime
  end
end
