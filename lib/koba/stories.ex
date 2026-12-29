defmodule Koba.Stories do
  @moduledoc """
  Check a group of Markdown documents and return their formatted text.
  The caller owns file access. A bad group returns diagnostics only.

  This subset uses top-level backtick or tilde fences with up to three spaces
  before the marker. Only exact `story` and `gherkin` labels have meaning.
  Skip HTML comments in prose and Gherkin. Keep markers in same-line code
  spans and code fences literal. In Gherkin, skip doc strings with triple quotes or backticks.
  This is not a general Markdown or Gherkin parser.
  """

  @open ~r/\A {0,3}(`{3,}|~{3,})(.*)\z/
  @close ~r/\A {0,3}(`{3,}|~{3,})[ \t]*\z/
  # Read from the left: code on one line hides a comment marker, and a comment hides a backtick.
  @code_or_comment ~r/(`+)(?!`).*?(?<!`)\1(?!`)|<!--(.*)\z/
  @doc_string ~r/\A[ \t]*("""|```)[^"`]*\z/
  @scenario ~r/\A[ \t]*Scenario(?:[ \t]+Outline)?[ \t]*:[ \t]*([A-Z][A-Z0-9-]*)(?=[ \t]|[.:]|\z)(.*)\z/
  @id ~r/\A[A-Z][A-Z0-9]*(?:-[A-Z0-9]+)*\z/
  @placeholder ~r/\A(?:TODO|TBD|TBC|FIXME|XXX|\?+|\.{3}|…|<[^>]+>|\[[^\]]+\]|\{\{[^}]+\}\})[.!?]?\z/i
  @clauses [
    {"when", ~r/\A(When|As[ \t]+an?)[ \t]+(.+)\z/i,
     "Start with When, As a or As an and give the context."},
    {"want", ~r/\A(I[ \t]+want(?:[ \t]+to)?)[ \t]+(.+)\z/i,
     "Start with I want and give the goal."},
    {"benefit", ~r/\A(so(?:[ \t]+that)?(?:[ \t]+I[ \t]+can)?)[ \t]+(.+)\z/i,
     "Start with so or so that and give the reason."}
  ]

  @doc "Resolve stories across the whole group. Keep the original file order and line numbers."
  def check(files), do: collect(files, [])

  defp collect([file | rest], documents), do: collect(rest, [document(file) | documents])
  defp collect([], documents), do: resolve(Enum.reverse(documents))
  defp collect(_, _), do: {:error, [invalid("<input>")]}

  defp resolve(documents) do
    {documents, scenarios} = Enum.map_reduce(documents, %{}, &index_scenarios/2)
    {results, _ids} = Enum.map_reduce(documents, MapSet.new(), &lint(&1, &2, scenarios))
    errors = Enum.flat_map(results, & &1.errors)

    cond do
      Enum.all?(documents, &(&1.stories == [])) and not Enum.any?(errors, &(&1.rule == "input")) ->
        path = if documents == [], do: "<input>", else: hd(documents).path
        missing = error(path, 1, "no-stories", "Add a fenced story to the supplied documents.")
        {:error, [missing | errors]}

      errors != [] ->
        {:error, errors}

      true ->
        {:ok, Enum.map(results, & &1.file)}
    end
  end

  defp document({path, source}) when is_binary(path) and is_binary(source) do
    if path != "" and String.valid?(path) and String.valid?(source) and
         not String.contains?(path, <<0>>) and not String.contains?(source, <<0>>) do
      lines =
        source
        |> then(&Regex.split(~r/\r\n|\n|\r/, &1, include_captures: true))
        |> Enum.chunk_every(2)
        |> Enum.with_index(1)
        |> Enum.map(fn
          {[text, ending], n} -> {n, text, ending}
          {[text], n} -> {n, text, ""}
        end)

      {stories, scenarios} = scan(lines, [], [])
      %{path: path, lines: lines, stories: stories, scenarios: scenarios, errors: []}
    else
      bad_document(path)
    end
  end

  defp document({path, _}), do: bad_document(path)
  defp document(_), do: bad_document("<input>")

  defp bad_document(path) do
    path =
      if is_binary(path) and path != "" and String.valid?(path) and
           not String.contains?(path, <<0>>), do: path, else: "<input>"

    %{path: path, lines: [], stories: [], scenarios: [], errors: [invalid(path)]}
  end

  defp invalid(path), do: error(path, 1, "input", "Give a path and UTF-8 Markdown text.")

  defp error(path, line, rule, message),
    do: %{path: path, line: line, rule: rule, message: message}

  # Consume a complete outer fence before looking for another opener.
  defp scan([], stories, scenarios), do: {Enum.reverse(stories), scenarios}

  defp scan([{line, text, _} | rest], stories, scenarios) do
    text = if line == 1, do: String.trim_leading(text, "\uFEFF"), else: text

    case Regex.run(@open, text) do
      [_, marker, info] ->
        if String.starts_with?(marker, "`") and String.contains?(info, "`") do
          scan(skip_comments(text, rest), stories, scenarios)
        else
          {body, tail} =
            Enum.split_while(rest, fn {_, value, _} -> not closes?(value, marker) end)

          case {String.trim(info), tail} do
            {"story", []} ->
              scan([], [{line, :unclosed} | stories], scenarios)

            {"story", [_closing | after_fence]} ->
              scan(after_fence, [{line, body} | stories], scenarios)

            {"gherkin", [_closing | after_fence]} ->
              scan(after_fence, stories, Enum.reverse(scenario_ids(body), scenarios))

            {_, []} ->
              scan([], stories, scenarios)

            {_, [_closing | after_fence]} ->
              scan(after_fence, stories, scenarios)
          end
        end

      nil ->
        scan(skip_comments(text, rest), stories, scenarios)
    end
  end

  # Do not remove comments from the source. Skip their lines only in the scanner.
  defp skip_comments(text, rest) do
    case Enum.find(Regex.scan(@code_or_comment, text), &match?([_, "", _], &1)) do
      nil -> rest
      [_, "", body] -> comment_end(body, rest)
    end
  end

  defp comment_end(text, rest) do
    case :binary.split(text, "-->") do
      [_, tail] ->
        skip_comments(tail, rest)

      [_] ->
        case rest do
          [] -> []
          [{_, next, _} | lines] -> comment_end(next, lines)
        end
    end
  end

  defp closes?(value, marker) do
    case Regex.run(@close, value) do
      [_, ending] ->
        byte_size(ending) >= byte_size(marker) and
          binary_part(ending, 0, 1) == binary_part(marker, 0, 1)

      nil ->
        false
    end
  end

  defp scenario_ids(lines), do: scenario_ids(lines, [])
  defp scenario_ids([], names), do: Enum.reverse(names)

  defp scenario_ids([{line, text, _} | rest], names) do
    case Regex.run(@doc_string, text) do
      [_, marker] ->
        tail = Enum.drop_while(rest, fn {_, value, _} -> trim(value) != marker end)
        scenario_ids(Enum.drop(tail, 1), names)

      nil ->
        scenario_ids(skip_comments(text, rest), scenario(line, text, names))
    end
  end

  defp scenario(line, text, names) do
    with [_, id, title] <- Regex.run(@scenario, text),
         true <- id?(id),
         title = Regex.replace(~r/\A[.:]/, title, "") |> trim(),
         true <- visible?(Regex.replace(~r/<!--.*?(?:-->|\z)/, title, "")) do
      [{line, id, title} | names]
    else
      _ -> names
    end
  end

  # Repeated examples with the same title can share a reference. A different title is ambiguous.
  defp index_scenarios(doc, names) do
    {errors, names} =
      Enum.map_reduce(Enum.reverse(doc.scenarios), names, fn {line, id, title}, seen ->
        case Map.fetch(seen, id) do
          {:ok, ^title} ->
            {nil, seen}

          {:ok, _} ->
            {error(
               doc.path,
               line,
               "duplicate-scenario",
               "Give #{id} a different ID or use the same title."
             ), seen}

          :error ->
            {nil, Map.put(seen, id, title)}
        end
      end)

    {%{doc | errors: doc.errors ++ Enum.reject(errors, &is_nil/1)}, names}
  end

  defp id?(id), do: id =~ @id and id =~ ~r/[0-9]/

  defp lint(doc, ids, scenarios) do
    {blocks, ids} = Enum.map_reduce(doc.stories, ids, &story(&1, &2, doc.path, scenarios))
    errors = Enum.sort_by(doc.errors ++ Enum.flat_map(blocks, & &1.errors), & &1.line)
    edits = Map.new(Enum.flat_map(blocks, & &1.edits))
    content = for {n, text, ending} <- doc.lines, into: "", do: Map.get(edits, n, text) <> ending
    {%{file: {doc.path, content}, errors: errors}, ids}
  end

  defp story({line, :unclosed}, ids, path, _scenarios) do
    bad = error(path, line, "fence", "Close the story with the same fence type and length.")
    {%{errors: [bad], edits: []}, ids}
  end

  defp story({line, body}, ids, path, scenarios) do
    if length(body) == 5 do
      [title | fields] = body
      {heading, ids} = title(title, path, ids)
      clauses = Enum.zip_with(Enum.take(fields, 3), @clauses, &clause(&1, &2, path))
      checks = checks(List.last(fields), path, scenarios)
      results = [heading | clauses] ++ [checks]

      {%{errors: Enum.flat_map(results, & &1.errors), edits: Enum.flat_map(results, & &1.edits)},
       ids}
    else
      at = line + min(length(body) + 1, 6)
      bad = error(path, at, "shape", "Give one title and four fields on five separate lines.")
      {%{errors: [bad], edits: []}, ids}
    end
  end

  defp title({line, text, _}, path, ids) do
    case Regex.run(~r/\AStory[ \t]*:[ \t]*([^ \t]+)(?:[ \t]+(.+))?\z/, trim(text)) do
      [_, id, title] ->
        cond do
          not id?(id) ->
            {bad(path, line, "story-id", "Use an ID such as J01 or US-17."), ids}

          MapSet.member?(ids, id) ->
            {bad(path, line, "duplicate-id", "Give #{id} a unique story ID."), ids}

          not visible?(title) or placeholder?(title) ->
            {placeholder(path, line), MapSet.put(ids, id)}

          true ->
            {edit(line, "Story: #{id} #{title}"), MapSet.put(ids, id)}
        end

      _ ->
        {bad(path, line, "title", "Use Story: followed by an ID and a short title."), ids}
    end
  end

  defp clause({line, text, _}, {rule, pattern, message}, path) do
    with [_, prefix, content] <- Regex.run(pattern, trim(text)),
         clean = Regex.replace(~r/[ \t]+,\z/, content, ","),
         true <- meaningful?(clean, rule) do
      if placeholder?(clean) do
        placeholder(path, line)
      else
        prefix = Regex.replace(~r/[ \t]+/, prefix, " ")
        edit(line, "  #{prefix} #{clean}")
      end
    else
      _ -> bad(path, line, rule, message)
    end
  end

  defp meaningful?(text, rule) do
    value = Regex.replace(~r/[.,!?]+\z/, text, "") |> trim()

    cond do
      not visible?(value) -> false
      Regex.match?(~r/,[ \t]*,\z/, text) -> false
      rule == "want" -> String.downcase(value) != "to"
      rule == "benefit" -> not Regex.match?(~r/\A(?:that|(?:that[ \t]+)?I[ \t]+can)\z/i, value)
      true -> true
    end
  end

  defp visible?(text), do: Regex.match?(~r/[^\p{Z}\p{Cf}\p{Cc}\s.,!?]/u, text)

  defp placeholder?(text) do
    plain = Regex.replace(~r/[\p{Cf}\p{Cc}]/u, text, "")
    value = trim(String.trim_trailing(plain, ","))
    bare = Regex.replace(~r/\A[("'*`]+|[)"'*`]+[.!?]?\z/, value, "")
    trim(bare) =~ @placeholder
  end

  defp placeholder(path, line),
    do: bad(path, line, "placeholder", "Replace the placeholder with the actual text.")

  defp checks({line, text, _}, path, scenarios) do
    with [_, values] <- Regex.run(~r/\AChecks[ \t]*:[ \t]*(.+)\z/, trim(text)),
         refs = Enum.map(String.split(values, ","), &trim/1),
         true <- Enum.all?(refs, &id?/1) do
      {errors, _} =
        Enum.map_reduce(refs, MapSet.new(), fn id, seen ->
          diagnostic =
            cond do
              MapSet.member?(seen, id) ->
                error(path, line, "duplicate-reference", "List #{id} only once.")

              not Map.has_key?(scenarios, id) ->
                error(
                  path,
                  line,
                  "missing-reference",
                  "Add a named scenario for #{id} or correct the reference."
                )

              true ->
                nil
            end

          {diagnostic, MapSet.put(seen, id)}
        end)

      %{
        errors: Enum.reject(errors, &is_nil/1),
        edits: [{line, "  Checks: " <> Enum.join(refs, ", ")}]
      }
    else
      _ ->
        bad(path, line, "checks", "List scenario IDs after Checks: with one comma between IDs.")
    end
  end

  defp trim(text), do: Regex.replace(~r/\A[ \t]+|[ \t]+\z/, text, "")
  defp edit(line, text), do: %{errors: [], edits: [{line, text}]}

  defp bad(path, line, rule, message),
    do: %{errors: [error(path, line, rule, message)], edits: []}
end
