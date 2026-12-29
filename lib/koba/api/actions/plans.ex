defmodule Koba.Api.Actions.Plans do
  @moduledoc "The actions of the page Plan. See `docs/specs/k84-act-through-mcp.md`."

  alias Koba.Api.Answer
  alias Koba.{Planner, Repo}
  alias Koba.Planner.{Item, Plan, Tracker}

  # A tracker can be slow, and the program waits for the answer.
  @wait 90_000

  def start(%{"repository" => name, "text" => text}) do
    case Enum.find(Planner.repositories(), &same?(&1, name)) do
      nil -> {:error, "not_found", "Koba has no clone of this repository."}
      name -> name |> Planner.start(text) |> plan()
    end
  end

  def revise(%{"plan" => id, "text" => text}),
    do: with({:ok, _} <- get(Plan, id), do: id |> Planner.revise(text) |> plan())

  def again(%{"plan" => id}),
    do: with({:ok, _} <- get(Plan, id), do: id |> Planner.again() |> plan())

  def close(%{"plan" => id}) do
    with {:ok, _} <- get(Plan, id) do
      :ok = Planner.close(id)
      {:ok, %{plan: id, removed: true}}
    end
  end

  def edit(%{"item" => id} = fields) do
    with {:ok, item} <- get(Item, id) do
      texts = %{"title" => item.title, "spec" => item.spec, "plan" => item.plan_text}
      new = for {name, value} <- fields, into: %{}, do: {new_name(name), value}
      known = Planner.parts(repository(item))

      new = Map.replace_lazy(new, "parts", &String.split(&1, ~r/\s*,\s*/, trim: true))

      if Map.get(new, "parts", []) -- (known ++ item.parts) != [],
        do: {:error, "not_done", "The repository does not have one of these parts."},
        else: item |> Planner.edit(Map.merge(texts, new), known) |> item(id)
    end
  end

  defp new_name("plan_text"), do: "plan"
  defp new_name(name), do: name

  def add(%{"item" => id, "status" => status} = fields) do
    with {:ok, item} <- get(Item, id),
         {:ok, target} <- target(Tracker.targets(repository(item)), fields["target"]),
         do: later(id, fn -> Planner.create(item, target, status) end)
  end

  defp target([{only, _name}], nil), do: {:ok, only}

  defp target(targets, wanted) do
    if List.keymember?(targets, wanted, 0) do
      {:ok, wanted}
    else
      names = Enum.map_join(targets, ", ", &elem(&1, 0))
      {:error, "not_done", "The field target must be one of #{names}."}
    end
  end

  def todo(%{"item" => id}),
    do: with({:ok, item} <- get(Item, id), do: later(id, fn -> Planner.todo(item) end))

  def drop(%{"item" => id}) do
    with {:ok, item} <- get(Item, id) do
      case Planner.drop(item) do
        :ok -> {:ok, %{item: id, removed: true}}
        {:error, text} -> {:error, "not_done", text}
      end
    end
  end

  # The work goes on when the program goes away, because a ticket can be half made then.
  defp later(id, work) do
    task = Task.Supervisor.async_nolink(Koba.Work.Programs, work)

    case Task.yield(task, @wait) do
      {:ok, result} -> item(result, id)
      nil -> Process.demonitor(task.ref, [:flush]) && item(:ok, id)
      {:exit, _reason} -> {:error, "error", "Koba has an error. The page Plan shows the draft."}
    end
  end

  defp get(kind, id) do
    case Repo.get(kind, id) do
      nil -> {:error, "not_found", "Koba does not know this ID."}
      found -> {:ok, found}
    end
  end

  defp repository(item), do: Repo.get!(Plan, item.plan_id).repository
  defp same?(one, other), do: String.downcase(one) == String.downcase(other)

  defp plan({:ok, plan}),
    do: {:ok, %{plan: plan.id, repository: plan.repository, state: plan.state}}

  defp plan({:error, text}), do: {:error, "not_done", Answer.clean(text)}

  defp item({:error, text}, _id), do: {:error, "not_done", Answer.clean(text)}

  defp item(_good, id) do
    item = Planner.item(id)
    fields = Map.take(item, [:title, :state, :parts, :number, :url])
    {:ok, Map.merge(fields, %{item: id, plan: item.plan_id, note: Answer.clean(item.error)})}
  end
end
