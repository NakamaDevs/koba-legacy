defmodule Koba.Security.Read do
  @moduledoc "The last read of one source for one repository. The last good time stays after a read that failed."
  use Ecto.Schema

  @primary_key false
  schema "security_reads" do
    field :source, :string, primary_key: true
    field :repository, :string, primary_key: true
    field :tried_at, :utc_datetime
    field :good_at, :utc_datetime
    field :error, :string

    # The packages that went to the source, and the ones that Koba left out because they are not public.
    field :checked, :integer, default: 0
    field :left_out, :integer, default: 0
  end
end
