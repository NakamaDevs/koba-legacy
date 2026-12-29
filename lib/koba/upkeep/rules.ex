defmodule Koba.Upkeep.Rules do
  @moduledoc """
  The file `.koba/board.json` of a repository: how its board must look. See
  `docs/specs/k44-keep-the-board-current.md`.

  The rules are a map with text keys, because they go to JSON and to the database.
  """

  @file_name ".koba/board.json"
  @order ~w(schema_version board text_from ignore milestones labels status stale assignee)
  @ignore %{"labels" => [], "authors" => [], "numbers" => []}
  @empty %{
    "schema_version" => 1,
    "board" => nil,
    "text_from" => [],
    "ignore" => @ignore,
    "milestones" => [],
    "labels" => [],
    "status" => nil,
    "stale" => nil,
    "assignee" => nil
  }
  @states ~w(started on_main in_production)

  def file_name, do: @file_name

  @doc """
  Reads the text of the file. `statuses` has the meanings that `koba.json` gives to the statuses of this
  repository. An error names the field.
  """
  def parse(text, statuses) do
    result =
      case Jason.decode(text) do
        {:ok, %{} = map} -> check(map, statuses)
        {:ok, _} -> {:error, "it must be an object"}
        {:error, error} -> {:error, "it is not valid JSON: #{Exception.message(error)}"}
      end

    with {:error, message} <- result, do: {:error, "#{@file_name}: #{message}"}
  end

  @doc "The same rules have the same digest, also when they come from the database."
  def digest(rules) do
    text = :erlang.term_to_binary(rules, [:deterministic, minor_version: 2])
    Base.encode16(:crypto.hash(:sha256, text), case: :lower)
  end

  @doc "The text for the file, without the fields that say nothing. The owner must see an empty `text_from`."
  def encode(rules) do
    rules = Map.merge(@empty, rules)

    fields =
      for key <- @order,
          rules[key] != @empty[key] or key in ~w(schema_version text_from),
          do: {key, rules[key]}

    Jason.encode!(Jason.OrderedObject.new(fields), pretty: true) <> "\n"
  end

  @doc "If this status means that an item is finished: `Done`, or what `koba.json` calls so."
  def ending?(status, statuses) do
    done? = &(is_binary(&1) and String.downcase(String.trim(&1)) == "done")
    done?.(status) or Enum.any?(statuses, fn {name, to} -> done?.(to) and same?(name, status) end)
  end

  @doc "Labels, statuses, and accounts compare without case."
  def same?(one, two), do: String.downcase(one) == String.downcase(two)

  defp check(map, statuses) do
    with :ok <- version(map["schema_version"]),
         :ok <- fields(nil, map, Map.keys(@empty)),
         rules = Map.merge(@empty, Map.reject(map, fn {_, value} -> value == nil end)),
         :ok <- board(rules),
         :ok <- texts("text_from", rules["text_from"]),
         {:ok, ignore} <- ignore(rules["ignore"]),
         {:ok, milestones} <- milestones(rules["milestones"]),
         :ok <- labels(rules["labels"]),
         {:ok, status} <- status(rules["status"], statuses),
         :ok <- stale(rules["stale"], statuses),
         :ok <- assignee(rules["assignee"], statuses) do
      {:ok, %{rules | "ignore" => ignore, "milestones" => milestones, "status" => status}}
    end
  end

  defp version(1), do: :ok
  defp version(_), do: {:error, "schema_version must be 1"}

  defp board(%{"board" => nil} = rules) do
    case Enum.find(~w(status stale assignee), &rules[&1]) do
      nil -> :ok
      field -> {:error, "#{field} needs board, the number of the GitHub project"}
    end
  end

  defp board(%{"board" => number}) when is_integer(number) and number > 0, do: :ok
  defp board(_), do: {:error, "board must be the number of a GitHub project"}

  defp ignore(%{} = ignore) do
    ignore = Map.merge(@ignore, ignore)

    with :ok <- fields("ignore", ignore, Map.keys(@ignore)),
         :ok <- texts("ignore.labels", ignore["labels"]),
         :ok <- texts("ignore.authors", ignore["authors"]) do
      if is_list(ignore["numbers"]) and Enum.all?(ignore["numbers"], &is_integer/1),
        do: {:ok, ignore},
        else: {:error, "ignore.numbers must be a list of numbers"}
    end
  end

  defp ignore(_), do: {:error, "ignore must be an object"}

  defp milestones(list) when is_list(list) do
    names = for %{"name" => name} <- list, do: name

    with :ok <- each(list, &milestone/1) do
      case names -- Enum.uniq(names) do
        [] -> {:ok, Enum.map(list, &complete/1)}
        [name | _] -> {:error, "milestones: #{name} is there twice"}
      end
    end
  end

  defp milestones(_), do: {:error, "milestones must be a list"}

  # As for the fields of the file, null is the same as no field.
  defp complete(milestone) do
    given = Map.reject(milestone, fn {_, value} -> value == nil end)
    Map.merge(%{"labels" => [], "about" => ""}, given)
  end

  defp milestone({%{"name" => name} = item, _index}) when is_binary(name) and name != "" do
    label = "milestones: #{name}"

    with :ok <- fields(label, item, ~w(name labels about)),
         item = complete(item),
         :ok <- texts("#{label}: labels", item["labels"]) do
      if is_binary(item["about"]), do: :ok, else: {:error, "#{label}: about must be text"}
    end
  end

  defp milestone({_, index}), do: {:error, ~s(milestones: item #{index} needs "name")}

  defp labels(list) when is_list(list) do
    each(list, fn {group, index} ->
      name = "labels: item #{index}"

      with %{} <- group || :none,
           :ok <- fields(name, group, ["one_of"]),
           [_ | _] = labels <- group["one_of"] || :none do
        texts("#{name}: one_of", labels)
      else
        {:error, _} = error -> error
        _ -> {:error, "#{name}: one_of must be a list of labels"}
      end
    end)
  end

  defp labels(_), do: {:error, "labels must be a list"}

  defp status(nil, _statuses), do: {:ok, nil}

  defp status(%{} = status, statuses) do
    status = Map.merge(%{"missing" => nil, "work" => []}, status)

    with :ok <- fields("status", status, ~w(missing work)),
         :ok <- missing(status["missing"], statuses),
         true <- is_list(status["work"]) || {:error, "status.work must be a list"},
         :ok <- each(status["work"], &work(&1, statuses)),
         do: {:ok, status}
  end

  defp status(_, _), do: {:error, "status must be an object"}

  defp missing(nil, _statuses), do: :ok
  defp missing(name, statuses), do: name("status.missing", name, statuses)

  defp work({%{} = work, index}, statuses) do
    name = "status.work: item #{index}"

    with :ok <- fields(name, work, ~w(when from to)),
         true <-
           work["when"] in @states ||
             {:error, "#{name}: when must be one of #{Enum.join(@states, ", ")}"},
         :ok <- names("#{name}: from", work["from"], statuses),
         do: name("#{name}: to", work["to"], statuses)
  end

  defp work({_, index}, _statuses), do: {:error, "status.work: item #{index} must be an object"}

  defp stale(nil, _statuses), do: :ok

  defp stale(%{} = stale, statuses) do
    with :ok <- fields("stale", stale, ~w(from days to)),
         :ok <- names("stale.from", stale["from"], statuses),
         true <-
           (is_integer(stale["days"]) and stale["days"] > 0) ||
             {:error, "stale.days must be a number of days, 1 or more"},
         do: name("stale.to", stale["to"], statuses)
  end

  defp stale(_, _), do: {:error, "stale must be an object"}

  defp assignee(nil, _statuses), do: :ok

  defp assignee(%{} = assignee, statuses) do
    with :ok <- fields("assignee", assignee, ["remove_in"]),
         do: names("assignee.remove_in", assignee["remove_in"], statuses)
  end

  defp assignee(_, _), do: {:error, "assignee must be an object"}

  defp names(field, [_ | _] = names, statuses) do
    Enum.find_value(names, :ok, fn name ->
      with :ok <- name(field, name, statuses), do: nil
    end)
  end

  defp names(field, _, _statuses), do: {:error, "#{field} must be a list of statuses"}

  defp name(field, name, statuses) do
    cond do
      not text?(name) ->
        {:error, "#{field} must be the name of a status"}

      ending?(name, statuses) ->
        {:error, "#{field}: #{name} means the end of an item, and no rule can use it"}

      true ->
        :ok
    end
  end

  defp texts(field, list) do
    if is_list(list) and Enum.all?(list, &text?/1),
      do: :ok,
      else: {:error, "#{field} must be a list of text"}
  end

  defp text?(value), do: is_binary(value) and String.trim(value) != ""

  defp fields(place, map, known) do
    case Map.keys(map) -- known do
      [] ->
        :ok

      [field | _] ->
        {:error, "#{place && "#{place}: "}unknown field #{inspect(field)}#{hint(field)}"}
    end
  end

  defp hint("schedule"), do: ". The time of the task is in koba.json"
  defp hint(_), do: ""

  defp each(list, check) do
    list
    |> Enum.with_index(1)
    |> Enum.find_value(:ok, fn item -> with :ok <- check.(item), do: nil end)
  end
end
