defmodule Koba.Work.StepsFile do
  @moduledoc """
  Reads one `.koba/steps.json` and checks each field. It reads no other file and it knows no other step, so
  `Koba.Work.StepsList` checks what needs the complete list. See `docs/specs/k40-steps-of-a-repository.md`.

  An error has the path, the line, the field, and what is right.
  """

  alias Koba.Work.StepsPattern

  @limit 32_000
  @top ~w(schema_version pattern remove steps)
  @fields ~w(name after title phase kind program limit acts not_needed next evidence context)
  @conditions ~w(no_question no_finding no_program no_text no_owner_criterion review_still_valid)
  @outcomes ~w(passed changes_needed missing_evidence failed needs_owner not_needed)
  # The kinds of evidence, and the other fields that each one can have.
  @evidence %{
    "handoff" => ~w(parts),
    "file" => ~w(path),
    "command" => ~w(run),
    "criteria" => [],
    "checks" => [],
    "review" => [],
    "scope" => [],
    "commit" => ~w(on),
    "pull_request" => ~w(state),
    "server_checks" => [],
    "tag" => []
  }
  @parts ~w(result summary decisions files evidence criteria findings questions data commit version pull_request acceptance)
  # A program with one of these words seems to push, merge, release, or deploy.
  @acting ~r/\b(deploy|release|publish|push|merge)\b/
  @koba_acting ~w(koba:push-main koba:pull-request koba:release)

  def conditions, do: @conditions
  def outcomes, do: @outcomes
  def evidence_kinds, do: Map.keys(@evidence)

  @type error :: %{path: String.t(), line: pos_integer(), field: String.t(), text: String.t()}

  @doc "The sentence of an error, for a page and for the refusal of a start."
  def sentence(%{path: path, line: line, field: field, text: text}),
    do: "#{path}, line #{line}, #{field}: #{text}"

  @doc """
  The content of the file, or each error. `part` is the folder of a part of the repository, or an empty
  text for the repository itself. A part cannot remove a step, change what comes next, or act.
  """
  @spec parse(String.t(), String.t(), String.t()) ::
          {:ok, %{pattern: String.t() | nil, remove: [String.t()], steps: [map()]}}
          | {:error, [error()]}
  def parse(text, path, part \\ "")

  def parse(text, path, _part) when byte_size(text) > @limit,
    do: {:error, [error(path, 1, "file", "The file is too long. The limit is 32,000 bytes.")]}

  def parse(text, path, part) do
    case Jason.decode(text) do
      {:ok, %{} = data} ->
        check(data, text, path, part)

      {:ok, _} ->
        {:error, [error(path, 1, "file", "The file must be one JSON object.")]}

      {:error, %Jason.DecodeError{position: position}} ->
        {:error, [error(path, line_at(text, position), "file", "This is not JSON.")]}
    end
  end

  defp check(data, text, path, part) do
    steps = if is_list(data["steps"]), do: data["steps"], else: []
    at = fn field -> line(text, ~r/"#{Regex.escape(field)}"\s*:/) end

    errors =
      for(
        key <- Map.keys(data),
        key not in @top,
        do: error(path, at.(key), key, "Koba does not know this field.")
      ) ++
        version(data["schema_version"], path, at) ++
        pattern(data, path, part, at) ++
        remove(data, path, part, at) ++
        if(is_map_key(data, "steps") and not is_list(data["steps"]),
          do: [error(path, at.("steps"), "steps", "This must be a list of steps.")],
          else: []
        ) ++
        doubles(steps, text, path) ++
        Enum.flat_map(steps, &step(&1, text, path, part))

    if errors == [],
      do:
        {:ok,
         %{
           pattern: data["pattern"],
           remove: data["remove"] || [],
           steps: Enum.map(steps, &Map.put(&1, "line", step_line(&1, text)))
         }},
      else: {:error, errors}
  end

  defp version(1, _path, _at), do: []

  defp version(_other, path, at),
    do: [error(path, at.("schema_version"), "schema_version", "This must be the number 1.")]

  defp pattern(%{"pattern" => _}, path, part, at) when part != "",
    do: [error(path, at.("pattern"), "pattern", "A part of a repository cannot name a pattern.")]

  defp pattern(%{"pattern" => pattern}, path, _part, at) do
    if pattern in StepsPattern.patterns(),
      do: [],
      else: [
        error(
          path,
          at.("pattern"),
          "pattern",
          "This must be one of: #{Enum.join(StepsPattern.patterns(), ", ")}."
        )
      ]
  end

  defp pattern(_data, _path, _part, _at), do: []

  defp remove(%{"remove" => _}, path, part, at) when part != "",
    do: [error(path, at.("remove"), "remove", "A part of a repository cannot remove a step.")]

  defp remove(%{"remove" => names}, path, _part, at) do
    if is_list(names) and Enum.all?(names, &is_binary/1),
      do: [],
      else: [error(path, at.("remove"), "remove", "This must be a list of the names of steps.")]
  end

  defp remove(_data, _path, _part, _at), do: []

  defp doubles(steps, text, path) do
    names = for %{"name" => "" <> name} <- steps, do: name

    for name <- Enum.uniq(names -- Enum.uniq(names)) do
      error(path, name_line(name, text), "name", "The name #{name} is in the file two times.")
    end
  end

  defp step(%{} = step, text, path, part) do
    line = step_line(step, text)
    wrong = fn field, words -> error(path, line, field, words) end
    name = step["name"]

    unknown =
      for key <- Map.keys(step),
          key not in @fields,
          do: wrong.(key, "Koba does not know this field.")

    (unknown ++
       List.flatten([
         if(not is_binary(name) or not (name =~ ~r/\A[a-z0-9][a-z0-9-]{0,29}\z/),
           do:
             wrong.(
               "name",
               "A name has small letters, digits, and `-`, and at most 30 characters."
             )
         ),
         text?(step, "after", 30) || wrong.("after", "This must be the name of a step."),
         text?(step, "title", 80) ||
           wrong.("title", "This must be a text of at most 80 characters."),
         member?(step, "phase", StepsPattern.phases()) ||
           wrong.("phase", "This must be one of: #{Enum.join(StepsPattern.phases(), ", ")}."),
         member?(step, "kind", StepsPattern.kinds()) ||
           wrong.("kind", "This must be one of: #{Enum.join(StepsPattern.kinds(), ", ")}."),
         text?(step, "program", 300) ||
           wrong.("program", "This must be a command of at most 300 characters."),
         (not is_map_key(step, "limit") or step["limit"] in 1..1440) ||
           wrong.("limit", "This must be a number of minutes from 1 to 1440."),
         (not is_map_key(step, "acts") or is_boolean(step["acts"])) ||
           wrong.("acts", "This must be true or false."),
         member?(step, "not_needed", @conditions) ||
           wrong.("not_needed", "This must be one of: #{Enum.join(@conditions, ", ")}."),
         acting(step, part, wrong),
         next(step, part, wrong),
         evidence(step["evidence"], wrong),
         context(step["context"], wrong)
       ]))
    |> Enum.filter(&is_map/1)
  end

  defp step(_other, text, path, _part),
    do: [error(path, line(text, ~r/"steps"\s*:/), "steps", "Each step must be a JSON object.")]

  defp text?(step, field, most) do
    value = step[field]

    not is_map_key(step, field) or
      (is_binary(value) and value != "" and String.length(value) <= most)
  end

  defp member?(step, field, list), do: not is_map_key(step, field) or step[field] in list

  # A part never acts. Without `acts`, a program that seems to act is an error.
  defp acting(%{"acts" => true}, part, wrong) when part != "",
    do: wrong.("acts", "A step of a part of a repository cannot push, merge, release, or deploy.")

  defp acting(%{"program" => "" <> program} = step, _part, wrong) do
    if step["acts"] != true and seems_to_act?(program) and
         step["name"] not in StepsPattern.acting(),
       do:
         wrong.(
           "program",
           "The program `#{program}` seems to push, merge, release, or deploy, and the step does not have `acts`."
         )
  end

  defp acting(_step, _part, _wrong), do: nil

  @doc "If the name of a program says that it pushes, merges, releases, or deploys."
  def seems_to_act?(program), do: program in @koba_acting or program =~ @acting

  defp next(%{"next" => _}, part, wrong) when part != "",
    do: wrong.("next", "A part of a repository cannot change what comes next.")

  defp next(%{"next" => %{} = next}, _part, wrong) do
    for {outcome, to} <- next do
      cond do
        outcome not in @outcomes ->
          wrong.(
            "next",
            "#{outcome} is not an outcome. The outcomes are: #{Enum.join(@outcomes, ", ")}."
          )

        outcome == "needs_owner" ->
          wrong.("next", "needs_owner always waits for the owner, and no file can change it.")

        not is_binary(to) ->
          wrong.(
            "next",
            "After #{outcome} comes `next`, the name of an earlier step, or `owner`."
          )

        outcome in ~w(failed missing_evidence) and to == "next" ->
          wrong.("next", "After #{outcome}, the run cannot go to the next step.")

        true ->
          nil
      end
    end
  end

  defp next(%{"next" => _}, _part, wrong),
    do: wrong.("next", "This must be an object with an outcome and what comes after it.")

  defp next(_step, _part, _wrong), do: nil

  defp evidence(nil, _wrong), do: nil

  defp evidence(list, wrong) when is_list(list) do
    for item <- list do
      kind = is_map(item) && item["kind"]
      fields = @evidence[kind]

      cond do
        fields == nil ->
          wrong.(
            "evidence",
            "The kind of a piece of evidence is one of: #{@evidence |> Map.keys() |> Enum.sort() |> Enum.join(", ")}."
          )

        Map.keys(item) -- ["kind" | fields] != [] ->
          wrong.(
            "evidence",
            "Evidence of the kind #{kind} has only these fields: #{Enum.join(["kind" | fields], ", ")}."
          )

        kind == "handoff" and
            not (is_list(item["parts"]) and item["parts"] != [] and item["parts"] -- @parts == []) ->
          wrong.(
            "evidence",
            "`parts` names the parts of the handoff: #{Enum.join(@parts, ", ")}."
          )

        kind == "file" and not path?(item["path"]) ->
          wrong.(
            "evidence",
            "`path` is a path in the repository, without `..` and without `/` at the start."
          )

        kind == "command" and not task?(item["run"]) ->
          wrong.("evidence", "`run` is a task of mise, for example `mise run docs:links`.")

        kind == "commit" and item["on"] not in ~w(ticket main) ->
          wrong.("evidence", "`on` is `ticket` or `main`.")

        true ->
          nil
      end
    end
  end

  defp evidence(_other, wrong), do: wrong.("evidence", "This must be a list.")

  defp context(nil, _wrong), do: nil

  defp context(list, wrong) when is_list(list) do
    for item <- list do
      case item do
        %{"from" => "" <> _, "parts" => [_ | _] = parts} = item when map_size(item) == 2 ->
          if parts -- @parts != [],
            do:
              wrong.(
                "context",
                "`parts` names the parts of a handoff: #{Enum.join(@parts, ", ")}."
              )

        %{"file" => file} = item when map_size(item) == 1 ->
          path?(file) || wrong.("context", "`file` is a path in the repository, without `..`.")

        %{"path" => path, "why" => "" <> _} = item when map_size(item) == 2 ->
          path?(path) || wrong.("context", "`path` is a path in the repository, without `..`.")

        %{"command" => command} = item when map_size(item) == 1 ->
          task?(command) ||
            wrong.("context", "`command` is a task of mise, for example `mise run routes`.")

        _ ->
          wrong.(
            "context",
            "An item of the context is `from` with `parts`, `file`, `path` with `why`, or `command`."
          )
      end
    end
  end

  defp context(_other, wrong), do: wrong.("context", "This must be a list.")

  @doc "If the text is a path that stays in the repository."
  def path?(path),
    do:
      is_binary(path) and path != "" and byte_size(path) <= 300 and
        not String.starts_with?(path, ["/", "~", "-"]) and ".." not in Path.split(path) and
        not (path =~ ~r/[\x00-\x1f]/)

  @doc "If the text is one task of mise, with no other program and no sign of the shell."
  def task?(command),
    do: is_binary(command) and command =~ ~r/\Amise run [A-Za-z0-9][A-Za-z0-9:_.-]{0,80}\z/

  defp error(path, line, field, text), do: %{path: path, line: line, field: field, text: text}

  defp step_line(%{"name" => "" <> name}, text), do: name_line(name, text)
  defp step_line(_step, text), do: line(text, ~r/"steps"\s*:/)

  defp name_line(name, text), do: line(text, ~r/"name"\s*:\s*"#{Regex.escape(name)}"/)

  # The line of the first place that has this text, or the first line.
  defp line(text, pattern) do
    case Regex.run(pattern, text, return: :index) do
      [{position, _} | _] -> line_at(text, position)
      _ -> 1
    end
  end

  defp line_at(text, position) do
    before = binary_part(text, 0, min(position, byte_size(text)))
    1 + length(:binary.matches(before, "\n"))
  end
end
