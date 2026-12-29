defmodule Koba.Projects.Option do
  @moduledoc "One setting of the owner that has no other place: a key and a small map. The owner changes it on a page."
  use Ecto.Schema

  alias Koba.Repo

  @primary_key {:key, :string, autogenerate: false}
  schema "options" do
    field :value, :map, default: %{}
    field :changed_at, :utc_datetime
  end

  @doc "The map of a key, or the default."
  def get(key, default \\ %{}) do
    case Repo.get(__MODULE__, key) do
      nil -> default
      option -> option.value
    end
  end

  def put(key, %{} = value) do
    Repo.insert!(%__MODULE__{key: key, value: value, changed_at: DateTime.utc_now(:second)},
      on_conflict: {:replace, [:value, :changed_at]},
      conflict_target: :key
    )

    :ok
  end
end
