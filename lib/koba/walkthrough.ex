defmodule Koba.Walkthrough do
  @moduledoc """
  The walkthrough of a ticket: how a feature works, which data goes where, and what a person can see when it
  runs (#45). A person reads it in about 5 minutes.

  The walkthrough is one text file in the repository, `docs/walkthroughs/NUMBER.md`. So a change of a diagram
  shows in a difference. It has these parts, each with a heading of two `#`:

      ## In short                        at most 3 sentences
      ## The data                        a table: Data | Where | Writer | Reader | Kept | Private
      ## The flow of the data            one `flowchart` in a block of `mermaid`
      ## How the parts work together     two headings of three `#`, each with one `sequenceDiagram`
      ## What we can see                 a table: Part | Logs | Metrics | Traces | Warnings
      ## Planned and built
      ## Where to look                   at most 5 lines, each with a file

  Each diagram has a line `Source: a recorded run` or `Source: the code`, and a paragraph that starts with
  `Text:` and says the same as the diagram. A name that Koba must find in the code is in backticks with its
  kind: `table:work_runs`, `column:work_runs.pause`, `file:lib/koba/work/pause.ex`, `event:koba.work.pause`.
  `service:NAME` is another service, and Koba does not look for it.

  A small change without new data, parts, or flow has one sentence, no heading, and no diagram.

  `check/2` is the program of the issue: a name that is not in the code is an error, and it stops the step.
  Data without a writer or a reader, and a part without telemetry, are gaps. A gap is not an error.
  """

  alias Koba.Command
  alias Koba.Walkthrough.Diagram

  @folder "docs/walkthroughs"
  @sections [
    {"short", "In short"},
    {"data", "The data"},
    {"flow", "The flow of the data"},
    {"parts", "How the parts work together"},
    {"see", "What we can see"},
    {"built", "Planned and built"},
    {"look", "Where to look"}
  ]
  # The plan of step 5 has only the data, the flow, and what we can see.
  @first ~w(data flow see)
  @none ["", "-", "none", "nobody", "not known", "unknown", "?"]
  @longest 120_000
  @reference ~r/`(table|column|file|event|service):([^`\s]+)`/
  @sources ["a recorded run", "the code"]

  @doc "The path of the walkthrough of a ticket in its repository."
  def path(number), do: Path.join(@folder, "#{file_name(number)}.md")

  defp file_name(number),
    do: number |> to_string() |> String.replace(~r/[^A-Za-z0-9_-]/, "-")

  @doc "The names of the parts, in their order, with their headings."
  def sections, do: @sections

  @doc """
  Reads the text of a walkthrough. Gives a map with `kind` (`:small` or `:full`), the `sections` by name, the
  rows of the two tables, the diagrams, the references, the gaps, and the `errors` of the form.
  """
  def parse(text) when is_binary(text) do
    text = String.slice(text, 0, @longest)
    {title, body} = title(text)
    parts = split(body)

    if parts == [] do
      small(title, body)
    else
      full(title, parts)
    end
  end

  defp title(text) do
    case String.split(String.trim_leading(text), "\n", parts: 2) do
      ["# " <> title, rest] -> {String.trim(title), rest}
      ["# " <> title] -> {String.trim(title), ""}
      _ -> {nil, text}
    end
  end

  # The headings of two `#` outside a block of code.
  defp split(body) do
    {parts, _code?} =
      body
      |> String.split("\n")
      |> Enum.reduce({[], false}, fn line, {parts, code?} ->
        cond do
          String.starts_with?(String.trim_leading(line), "```") ->
            {add(parts, line), not code?}

          not code? and String.starts_with?(line, "## ") ->
            {[{String.trim(String.trim_leading(line, "#")), []} | parts], code?}

          true ->
            {add(parts, line), code?}
        end
      end)

    parts |> Enum.reverse() |> Enum.map(fn {heading, lines} -> {heading, Enum.reverse(lines)} end)
  end

  defp add([], _line), do: []
  defp add([{heading, lines} | rest], line), do: [{heading, [line | lines]} | rest]

  defp small(title, body) do
    text = String.trim(body)

    errors =
      [
        text == "" && "The walkthrough is empty.",
        text =~ "```" && "A walkthrough without parts has no diagram.",
        length(sentences(text)) > 2 &&
          "A walkthrough without parts has one sentence. A change with new data, parts, or flow needs all parts."
      ]
      |> Enum.filter(& &1)

    %{
      kind: :small,
      title: title,
      text: text,
      sections: %{},
      data: [],
      telemetry: [],
      diagrams: [],
      look: [],
      references: references(text),
      gaps: [],
      errors: errors
    }
  end

  defp full(title, parts) do
    known = Map.new(@sections, fn {name, heading} -> {String.downcase(heading), name} end)

    sections =
      for {heading, lines} <- parts, name = known[String.downcase(heading)], into: %{} do
        {name, Enum.join(lines, "\n") |> String.trim()}
      end

    unknown =
      for {heading, _} <- parts, known[String.downcase(heading)] == nil do
        "Koba does not know the part \"#{heading}\"."
      end

    {data, data_errors} = table(sections["data"], ~w(Data Where Writer Reader Kept Private))
    {telemetry, see_errors} = table(sections["see"], ~w(Part Logs Metrics Traces Warnings))
    {diagrams, diagram_errors} = diagrams(sections)
    look = look(sections["look"])

    errors =
      unknown ++
        short_errors(sections["short"]) ++
        data_errors ++
        where_errors(data) ++ see_errors ++ diagram_errors ++ look_errors(sections, look)

    %{
      kind: :full,
      title: title,
      text: nil,
      sections: sections,
      data: data,
      telemetry: telemetry,
      diagrams: diagrams,
      look: look,
      references:
        references(Enum.map_join(parts, "\n", fn {_, lines} -> Enum.join(lines, "\n") end)),
      gaps: gaps(data, telemetry),
      errors: errors
    }
  end

  defp short_errors(nil), do: []

  defp short_errors(text) do
    if length(sentences(text)) > 3,
      do: ["The part \"In short\" has at most 3 sentences."],
      else: []
  end

  defp sentences(text),
    do:
      text |> String.split(~r/(?<=[.!?])\s+/, trim: true) |> Enum.reject(&(String.trim(&1) == ""))

  ## The tables

  # The rows of the first table of a part, as maps with the names of the columns in lower case.
  defp table(nil, _columns), do: {[], []}

  defp table(text, columns) do
    rows =
      for line <- String.split(text, "\n"),
          line = String.trim(line),
          String.starts_with?(line, "|"),
          do: cells(line)

    case rows do
      [head | rest] ->
        names = Enum.map(head, &String.downcase/1)
        wanted = Enum.map(columns, &String.downcase/1)
        rows = Enum.reject(rest, fn row -> Enum.all?(row, &(&1 =~ ~r/\A:?-+:?\z/)) end)

        cond do
          names != wanted ->
            {[], ["The table needs these columns in this order: #{Enum.join(columns, ", ")}."]}

          rows == [] ->
            {[], ["The table with #{hd(columns)} has no line."]}

          bad = Enum.find(rows, &(length(&1) != length(names))) ->
            {[], ["The line \"#{hd(bad)}\" of a table does not have #{length(names)} cells."]}

          true ->
            maps = Enum.map(rows, &Map.new(Enum.zip(names, &1)))

            empty =
              for row <- maps, {name, ""} <- row do
                "The line \"#{row[hd(names)]}\" has nothing in #{name}. Write \"none\" when there is none."
              end

            {maps, empty}
        end

      [] ->
        {[], ["The part needs a table with these columns: #{Enum.join(columns, ", ")}."]}
    end
  end

  defp cells(line) do
    line
    |> String.trim("|")
    |> String.split(~r/(?<!\\)\|/)
    |> Enum.map(&String.trim/1)
  end

  defp where_errors(data) do
    for row <- data, references(row["where"]) == [] do
      "The data \"#{row["data"]}\" must say where it is saved, as `table:NAME`, `column:TABLE.COLUMN`, " <>
        "`file:PATH`, or `service:NAME`."
    end
  end

  ## The diagrams

  defp diagrams(sections) do
    flow = blocks(sections["flow"])

    journeys =
      for {heading, text} <- subsections(sections["parts"]), block <- blocks(text) do
        Map.put(block, :heading, heading)
      end

    flow_errors =
      case {sections["flow"], flow} do
        {nil, _} -> []
        {_, [%{kind: :flow}]} -> []
        _ -> ["The part \"The flow of the data\" has one diagram, and it is a flowchart."]
      end

    journey_errors =
      cond do
        sections["parts"] == nil ->
          []

        length(journeys) != 2 or Enum.any?(journeys, &(&1.kind != :sequence)) ->
          [
            "The part \"How the parts work together\" has two headings of three #: one sequence diagram for " <>
              "the main journey, and one for the most important failure."
          ]

        true ->
          []
      end

    all =
      Enum.map(flow, &Map.put(&1, :heading, "The flow of the data")) ++ journeys

    drawn = Enum.map(all, &draw/1)
    errors = flow_errors ++ journey_errors ++ Enum.flat_map(drawn, & &1.errors)
    {drawn, errors}
  end

  defp subsections(nil), do: []

  defp subsections(text) do
    text
    |> String.split(~r/^### /m)
    |> Enum.drop(1)
    |> Enum.map(fn part ->
      [heading | rest] = String.split(part, "\n", parts: 2)
      {String.trim(heading), Enum.join(rest, "\n")}
    end)
  end

  # Each block of `mermaid` of a text, with its line `Source:` and its paragraph `Text:`.
  defp blocks(nil), do: []

  defp blocks(text) do
    for [_, code] <- Regex.scan(~r/```mermaid[^\n]*\n(.*?)```/s, text) do
      %{
        kind: Diagram.kind(code),
        code: String.trim(code),
        source: source(text),
        text: said(text)
      }
    end
  end

  defp source(text) do
    case Regex.run(~r/^Source:\s*(.+)$/mi, text) do
      [_, source] -> source |> String.trim() |> String.trim_trailing(".") |> String.downcase()
      _ -> nil
    end
  end

  defp said(text) do
    case Regex.run(~r/^Text:\s*(.+?)(?:\n\s*\n|\z)/ms, text) do
      [_, said] -> String.trim(said)
      _ -> nil
    end
  end

  defp draw(block) do
    name = block.heading

    {model, problems} =
      case Diagram.read(block.code) do
        {:ok, model} -> {model, []}
        {:error, text} -> {nil, ["The diagram of \"#{name}\": #{text}"]}
      end

    errors =
      (problems ++
         [
           block.source not in @sources &&
             "The diagram of \"#{name}\" needs the line \"Source: a recorded run\" or \"Source: the code\".",
           block.text in [nil, ""] &&
             "The diagram of \"#{name}\" needs a paragraph that starts with \"Text:\" and says the same.",
           ((model && block.kind == :sequence) and length(model.parts) > 8) &&
             "The sequence diagram of \"#{name}\" has more than 8 parts."
         ])
      |> Enum.filter(&is_binary/1)

    Map.merge(block, %{model: model, errors: errors})
  end

  ## Where to look

  defp look(nil), do: []

  defp look(text) do
    for line <- String.split(text, "\n"),
        line = String.trim(line),
        line =~ ~r/\A(?:[-*]|\d+\.)\s/ do
      files = for {"file", path} <- references(line), do: path
      %{text: Regex.replace(~r/\A(?:[-*]|\d+\.)\s+/, line, ""), file: List.first(files)}
    end
  end

  defp look_errors(%{"look" => "" <> _}, look) do
    [
      look == [] && "The part \"Where to look\" needs a list of places in the code.",
      length(look) > 5 && "The part \"Where to look\" has at most 5 places.",
      Enum.any?(look, &(&1.file == nil)) &&
        "Each line of \"Where to look\" names one file, as `file:PATH`."
    ]
    |> Enum.filter(&is_binary/1)
  end

  defp look_errors(_sections, _look), do: []

  ## The names and the gaps

  @doc "Each name of a text that Koba can look for, as `{kind, name}`, one time each."
  def references(nil), do: []

  def references(text) do
    @reference
    |> Regex.scan(text)
    |> Enum.map(fn [_, kind, name] -> {kind, name} end)
    |> Enum.uniq()
  end

  defp gaps(data, telemetry) do
    owners =
      for row <- data, who <- ~w(writer reader), none?(row[who]) do
        %{
          kind: "data",
          name: row["data"],
          text: "The data \"#{row["data"]}\" has no #{who}."
        }
      end

    quiet =
      for row <- telemetry, Enum.all?(~w(logs metrics traces warnings), &none?(row[&1])) do
        %{
          kind: "telemetry",
          name: row["part"],
          text: "The part \"#{row["part"]}\" has no telemetry."
        }
      end

    owners ++ quiet
  end

  defp none?(value), do: String.downcase(String.trim(value || "")) in @none

  ## The check

  @doc """
  Checks a walkthrough. `options`:

    * `:stage` - `:first` for the plan of step 5, which needs only the data, the flow, and what we can see,
      or `:final`
    * `:folder` - the folder of the repository. Without it, Koba cannot look for the names, and says so
    * `:private` - the names that a public repository must not show

  Gives `{:ok, walkthrough}` or `{:error, [text], walkthrough}`. The walkthrough has `checked?`, which is
  false when Koba did not look for the names.
  """
  def check(text, options \\ []) do
    walkthrough = parse(text)
    stage = options[:stage] || :final
    folder = options[:folder]

    errors =
      walkthrough.errors ++
        missing(walkthrough, stage) ++
        private(text, options[:private] || []) ++
        if(folder, do: names(walkthrough.references, folder), else: [])

    walkthrough = Map.merge(walkthrough, %{errors: errors, checked?: folder != nil})
    if errors == [], do: {:ok, walkthrough}, else: {:error, errors, walkthrough}
  end

  defp missing(%{kind: :small}, _stage), do: []

  defp missing(%{sections: sections}, stage) do
    for {name, heading} <- @sections,
        stage == :final or name in @first,
        String.trim(sections[name] || "") == "" do
      "The part \"#{heading}\" is missing or empty."
    end
  end

  # A public repository gets no private name. The text of the error does not repeat the name.
  defp private(text, names) do
    lower = String.downcase(text)

    found =
      Enum.count(names, fn name ->
        name = String.downcase(to_string(name))
        byte_size(name) > 2 and String.contains?(lower, name)
      end)

    mail = text =~ ~r/[\w.+-]+@[\w-]+\.[\w.-]+/

    [
      found > 0 &&
        "The walkthrough has #{found} private names. A public repository gets no private name.",
      mail && "The walkthrough has a mail address. Use example data."
    ]
    |> Enum.filter(&is_binary/1)
  end

  @doc "The names of these references that the code of `folder` does not have, as texts of errors."
  def names(references, folder) do
    for {kind, name} <- references, kind != "service", not exists?(kind, name, folder) do
      "The #{kind} #{name} is not in the code of this revision."
    end
  end

  defp exists?("file", path, folder) do
    safe? = Path.type(path) == :relative and ".." not in Path.split(path)
    safe? and tracked?(folder, path)
  end

  defp exists?("table", name, folder), do: name =~ ~r/\A\w+\z/ and tables(folder, name) != []

  defp exists?("column", name, folder) do
    case String.split(name, ".") do
      [table, column] ->
        table =~ ~r/\A\w+\z/ and column =~ ~r/\A\w+\z/ and
          Enum.any?(tables(folder, table), &column?(&1, column))

      _ ->
        false
    end
  end

  # A telemetry event is `[:koba, :work, :pause]` in Elixir, and `koba.work.pause` in a text.
  defp exists?("event", name, folder) do
    list = "[" <> (name |> String.split(".") |> Enum.map_join(", ", &":#{&1}")) <> "]"
    Enum.any?(Enum.uniq([name, list]), &(found(folder, &1) != []))
  end

  defp exists?(_kind, _name, _folder), do: false

  defp tracked?(folder, path) do
    match?({_, 0}, git(folder, ["ls-files", "--error-unmatch", "--", path]))
  end

  # The texts of the files that make or describe this table.
  defp tables(folder, name) do
    quoted = Regex.escape(name)

    pattern =
      Regex.compile!(
        "(?:table\\(\\s*[:\"']#{quoted}\\b|schema\\s+\"#{quoted}\"|create_table\\s*\\(?\\s*[:\"']#{quoted}\\b|" <>
          "CREATE\\s+TABLE\\s+(?:IF\\s+NOT\\s+EXISTS\\s+)?[\"`]?(?:\\w+\\.)?#{quoted}\\b|" <>
          "__tablename__\\s*=\\s*[\"']#{quoted}[\"']|model\\s+#{quoted}\\s*\\{)",
        "i"
      )

    for path <- found(folder, name),
        {:ok, text} <- [File.read(Path.join(folder, path))],
        text =~ pattern,
        do: text
  end

  defp column?(text, column) do
    quoted = Regex.escape(column)
    base = String.replace_suffix(column, "_id", "")

    text =~ Regex.compile!("(?:[:\"'`]#{quoted}\\b|\\b#{quoted}\\s+\\w+)") or
      (column in ~w(inserted_at updated_at) and text =~ "timestamps") or
      (base != column and
         text =~ Regex.compile!("(?:belongs_to|references)\\s*\\(?\\s*:#{base}\\b"))
  end

  # The tracked files that have this text, at most 400 of them.
  defp found(folder, text) do
    case git(folder, ["grep", "-I", "-l", "-F", "-e", text]) do
      {out, 0} -> out |> String.split("\n", trim: true) |> Enum.take(400)
      _ -> []
    end
  end

  defp git(folder, arguments),
    do: Command.run(["git", "--no-optional-locks", "-C", folder | arguments], timeout: 60)
end
