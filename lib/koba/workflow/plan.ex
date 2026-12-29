defmodule Koba.Workflow.Plan do
  @moduledoc "Validate a local plan and put each step after its dependencies."

  @fields ~w(id revision issue tree scope exclusions questions acceptance done targets steps holds workers timeout_ms)
  @step ~w(id repo kind needs criteria input expect)
  @actions ~w(check part review join release deploy acceptance)
  @targets ~w(local release deploy)
  @id ~r/\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}\z/
  @repo ~r/\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}\/[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}\z/

  def validate(plan), do: validate(plan, :synthetic)

  def validate(plan, mode)
      when is_map(plan) and not is_struct(plan) and mode in [:synthetic, :local, :sdlc] do
    plan = Map.merge(%{"workers" => 2, "timeout_ms" => 1_000, "holds" => %{}}, plan)

    fields =
      case mode do
        :synthetic -> @fields
        :local -> ["profile" | @fields]
        :sdlc -> ["profile", "checkout" | @fields]
      end

    with true <- keys?(plan, fields),
         true <- profile?(plan, mode),
         true <- id?(plan["id"]) and plan["revision"] in 1..1_000_000,
         true <- text?(plan["scope"]) and criteria?(plan) and targets?(plan["targets"]),
         true <- plan["workers"] in 1..4 and plan["timeout_ms"] in 1..5_000,
         true <- list?(plan["steps"], 64) and plan["steps"] != [],
         true <- Enum.all?(plan["steps"], &step?(&1, plan)),
         ids = Enum.map(plan["steps"], & &1["id"]),
         true <- unique?(ids) and holds?(plan, ids) and covered?(plan),
         true <- context?(plan, ids),
         true <- Enum.all?(plan["steps"], &subset?(&1["needs"], ids)),
         {:ok, ordered} <- order(plan["steps"], [], []) do
      {:ok, %{plan | "steps" => ordered}}
    else
      false -> {:error, :invalid_plan}
      error -> error
    end
  end

  def validate(_, _), do: {:error, :invalid_plan}

  defp profile?(_plan, :synthetic), do: true
  defp profile?(plan, :local), do: plan["profile"] == "koba"

  defp profile?(plan, :sdlc) do
    checkout = plan["checkout"]

    plan["profile"] == "sdlc" and keys?(checkout, ~w(id revision digest)) and
      id?(checkout["id"]) and checkout["revision"] in 1..1_000_000 and id?(checkout["digest"])
  end

  defp keys?(map, keys), do: is_map(map) and not is_struct(map) and subset?(Map.keys(map), keys)
  defp id?(value), do: is_binary(value) and value =~ @id

  defp text?(value),
    do:
      is_binary(value) and byte_size(value) in 1..512 and String.valid?(value) and
        String.trim(value) != "" and not String.contains?(value, <<0>>)

  defp list?(values, maximum), do: is_list(values) and length(values) <= maximum
  defp unique?(list), do: length(list) == length(Enum.uniq(list))
  defp subset?(list, choices), do: Enum.all?(list, &(&1 in choices))

  defp context?(plan, ids) do
    issue = plan["issue"]
    tree = plan["tree"]
    questions = plan["questions"]
    exclusions = plan["exclusions"]

    keys?(issue, ~w(repo number title)) and text?(issue["title"]) and
      Map.has_key?(plan["targets"], issue["repo"]) and
      (id?(issue["number"]) or (is_integer(issue["number"]) and issue["number"] > 0)) and
      plan["id"] == Koba.Workflow.id(issue["repo"], issue["number"]) and
      keys?(tree, Map.keys(plan["targets"])) and map_size(tree) == map_size(plan["targets"]) and
      Enum.all?(Map.values(tree), &id?/1) and
      keys?(questions, ids) and Enum.all?(Map.values(questions), &text?/1) and
      list?(exclusions, 32) and unique?(exclusions) and Enum.all?(exclusions, &text?/1)
  end

  defp criteria?(plan) do
    criteria = plan["acceptance"]

    is_map(criteria) and map_size(criteria) in 1..64 and
      Enum.all?(criteria, fn {id, text} -> id?(id) and text?(text) end) and
      list?(plan["done"], 64) and unique?(plan["done"]) and
      Enum.sort(plan["done"]) == Enum.sort(Map.keys(criteria))
  end

  defp targets?(targets) do
    is_map(targets) and map_size(targets) in 1..16 and
      Enum.all?(targets, fn {repo, target} ->
        is_binary(repo) and repo =~ @repo and target in @targets
      end)
  end

  defp step?(step, plan) do
    keys?(step, @step) and id?(step["id"]) and Map.has_key?(plan["targets"], step["repo"]) and
      list?(step["needs"], 64) and unique?(step["needs"]) and
      list?(step["criteria"], 64) and step["criteria"] != [] and unique?(step["criteria"]) and
      subset?(step["criteria"], plan["done"]) and operation?(step, plan["profile"])
  end

  defp operation?(%{"kind" => "local"} = step, "koba") do
    step["id"] in ~w(diff format criteria) and step["needs"] == [] and
      is_binary(step["input"]) and step["input"] =~ ~r/\A[0-9a-f]{64}\z/ and
      not Map.has_key?(step, "expect")
  end

  defp operation?(%{"kind" => "local"} = step, "sdlc") do
    step["needs"] == [] and not Map.has_key?(step, "expect") and
      case step["id"] do
        "upload" -> step["input"] in ~w(original corrected)
        "guide" -> id?(step["input"])
        _ -> false
      end
  end

  defp operation?(%{"kind" => "join", "needs" => needs} = step, _profile),
    do: needs != [] and not Map.has_key?(step, "input") and not Map.has_key?(step, "expect")

  defp operation?(step, nil),
    do: step["kind"] in ~w(check part review) and text?(step["input"]) and text?(step["expect"])

  defp operation?(_, _), do: false

  defp covered?(plan) do
    steps = plan["steps"]

    subset?(plan["done"], Enum.flat_map(steps, & &1["criteria"])) and
      subset?(Map.keys(plan["targets"]), Enum.map(steps, & &1["repo"]))
  end

  defp holds?(plan, ids) do
    holds = plan["holds"]

    keys?(holds, ~w(workspace repositories actions steps)) and
      Map.get(holds, "workspace", false) in [true, false] and
      Enum.all?(
        %{"repositories" => Map.keys(plan["targets"]), "actions" => @actions, "steps" => ids},
        fn {name, choices} ->
          values = Map.get(holds, name, [])
          list?(values, 64) and unique?(values) and subset?(values, choices)
        end
      )
  end

  defp order([], _, ordered), do: {:ok, ordered}

  defp order(steps, done, ordered) do
    case Enum.split_with(steps, &subset?(&1["needs"], done)) do
      {[], _} -> {:error, :cycle}
      {ready, rest} -> order(rest, done ++ Enum.map(ready, & &1["id"]), ordered ++ ready)
    end
  end

  @doc "Only a local check can run. A target can add a hold, never permission."
  def steps(plan) do
    gates =
      Enum.flat_map(Enum.sort(plan["targets"]), fn {repo, target} ->
        needs = for step <- plan["steps"], step["repo"] == repo, do: step["id"]

        actions =
          case target do
            "local" -> []
            "release" -> ["release"]
            "deploy" -> ~w(release deploy acceptance)
          end

        {gates, _} =
          Enum.map_reduce(actions, needs, fn action, needs ->
            id = "gate:#{action}:#{repo}"

            {%{
               "id" => id,
               "kind" => "gate",
               "action" => action,
               "repo" => repo,
               "needs" => needs,
               "criteria" => []
             }, [id]}
          end)

        gates
      end)

    plan["steps"] ++ gates
  end
end
