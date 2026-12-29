defmodule Koba.Groups do
  @moduledoc """
  A name for a list of repositories, from any tracker. A group opens the pages with a filter for its
  repositories, as `?repos=a,b`. See issue 9.
  """
  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Koba.Repo

  @topic "groups"
  @longest 60

  schema "repository_groups" do
    field :name, :string
    field :repositories, {:array, :string}, default: []
    field :changed_at, :utc_datetime
  end

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  defp broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :groups_changed)

  def all, do: Repo.all(from g in __MODULE__, order_by: fragment("lower(?)", g.name))

  def get(id), do: Repo.get(__MODULE__, id)

  @doc "The group with these repositories and no other, or nil. The order does not count."
  def of(repositories) do
    wanted = key(repositories)
    wanted != [] && Enum.find(all(), &(key(&1.repositories) == wanted))
  end

  defp key(repositories),
    do: repositories |> Enum.map(&String.downcase/1) |> Enum.uniq() |> Enum.sort()

  @doc "The value of the filter `repos` for a group."
  def filter(group), do: Enum.join(group.repositories, ",")

  def create(name, repositories) do
    with {:ok, name} <- name(name, nil),
         {:ok, repositories} <- repositories(repositories) do
      Repo.insert!(%__MODULE__{name: name, repositories: repositories, changed_at: now()})
      broadcast()
      :ok
    end
  end

  @doc "Changes the name, the repositories, or the two."
  def change(id, name, repositories) do
    with %__MODULE__{} = group <- get(id) || {:error, "Koba does not know this group"},
         {:ok, name} <- name(name, id),
         {:ok, repositories} <- repositories(repositories) do
      group
      |> Ecto.Changeset.change(name: name, repositories: repositories, changed_at: now())
      |> Repo.update!()

      broadcast()
      :ok
    end
  end

  def rename(id, name) do
    case get(id) do
      nil -> {:error, "Koba does not know this group"}
      group -> change(id, name, group.repositories)
    end
  end

  def delete(id) do
    Repo.delete_all(from g in __MODULE__, where: g.id == ^id)
    broadcast()
    :ok
  end

  defp name(name, id) do
    name = name |> to_string() |> String.trim()
    taken = Enum.find(all(), &(String.downcase(&1.name) == String.downcase(name) and &1.id != id))

    cond do
      name == "" ->
        {:error, "The group needs a name"}

      String.length(name) > @longest ->
        {:error, "The name can have #{@longest} characters at most"}

      name =~ "," ->
        {:error, "The name cannot have a comma"}

      taken ->
        {:error, "Another group has this name"}

      true ->
        {:ok, name}
    end
  end

  defp repositories(repositories) do
    names =
      repositories
      |> List.wrap()
      |> Enum.filter(&(is_binary(&1) and &1 =~ ~r{\A[\w.-]+/[\w.-]+\z}))
      |> Enum.uniq_by(&String.downcase/1)
      |> Enum.sort_by(&String.downcase/1)

    if names == [], do: {:error, "Select one repository or more"}, else: {:ok, names}
  end

  defp now, do: DateTime.utc_now(:second)
end
