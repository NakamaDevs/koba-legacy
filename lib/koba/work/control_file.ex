defmodule Koba.Work.ControlFile do
  @moduledoc """
  Explains a control file for the question to the owner: what the file does, what does not work without
  the change, since when the ticket has it, and which rights it asks for. Koba reads all of this from the
  difference that the gate saved, so the answer of the owner is for the same text. It also says which
  answer the facts recommend. See `docs/specs/k28-ask-at-once.md`.
  """

  alias Koba.Tickets.Progress
  alias Koba.Work.Evidence

  @good ~w(done nothing_to_do changes_needed)
  @triggers [
    {"workflow_dispatch", "a start by hand"},
    {"workflow_call", "a call from another workflow"},
    {"pull_request_target", "a pull request, with the rights of the main branch"},
    {"pull_request", "a pull request"},
    {"push", "a push"},
    {"schedule", "a schedule"},
    {"release", "a release"},
    {"issue_comment", "a comment"},
    {"issues", "a change of an issue"}
  ]
  @rights %{
    "contents" => "change the code and the releases of the repository",
    "packages" => "publish packages and images",
    "id-token" => "get a token for a cloud account",
    "pull-requests" => "change pull requests",
    "issues" => "change issues",
    "actions" => "start and stop workflows",
    "deployments" => "make deployments",
    "checks" => "write the results of checks",
    "statuses" => "write the status of a commit",
    "security-events" => "write security results",
    "pages" => "publish the pages of the repository",
    "attestations" => "sign what it builds"
  }

  @doc """
  The parts of the question about these files. `control` is from the proof of the gate, and `attempts` are
  the attempts of the run in their order.
  """
  def explain(control, attempts) do
    files = control["files"] |> Map.keys() |> Enum.sort()
    changes = changes(control["diff"] || "")
    reasons = Evidence.reasons(attempts, files)
    review = review(attempts, files)

    %{
      "files" => for(file <- files, do: file(file, changes[file], attempts)),
      "reasons" => reasons,
      "review" => review.text,
      "recommended" => recommended(review, reasons)
    }
  end

  # An open finding, no review, or no reason is a fact against the change. Without such a fact, Koba does
  # not know more than the owner, so it recommends nothing.
  defp recommended(%{open: [_ | _]}, _reasons),
    do: %{"answer" => "Take it out", "reason" => "The review has an open finding."}

  defp recommended(%{read?: false}, _reasons),
    do: %{"answer" => "Take it out", "reason" => "No review read this change."}

  defp recommended(_review, []),
    do: %{
      "answer" => "Take it out",
      "reason" => "No decision of an agent says why the ticket needs this change."
    }

  defp recommended(_review, _reasons), do: nil

  defp review(attempts, files) do
    last =
      attempts
      |> Enum.filter(&(&1.step == 10 and not &1.old and &1.handoff != nil and &1.state in @good))
      |> List.last()

    case last do
      nil ->
        %{read?: false, open: [], text: "No review read this change."}

      %{handoff: handoff} ->
        findings = handoff["findings"] || []
        open = for %{"open" => true, "text" => text} <- findings, do: text
        here = for %{"file" => file, "text" => text} <- findings, file in files, do: text

        text =
          cond do
            open != [] ->
              "The review has #{count(open, "open finding")}: #{Enum.join(open, "; ")}"

            here != [] ->
              "The review had #{count(here, "finding")} about these files, and none is open."

            true ->
              "The review read this change and has no finding."
          end

        %{read?: true, open: open, text: text}
    end
  end

  defp count([_], word), do: "1 #{word}"
  defp count(list, word), do: "#{length(list)} #{word}s"

  defp file(path, change, attempts) do
    change = change || %{new?: false, text: ""}
    kind = kind(path)

    %{
      "file" => path,
      "new" => change.new?,
      "does" => does(kind, path, change.text),
      "without" => without(kind, path, change),
      "since" => since(path, attempts),
      "rights" => if(kind == :workflow, do: rights(change.text), else: [])
    }
  end

  defp kind(path) do
    cond do
      path =~ ~r{\A\.github/workflows/[^/]+\.ya?ml\z} -> :workflow
      path =~ ~r{\A\.github/} -> :github
      path =~ ~r{(?:\A|/)\.koba/steps/\d+\.md\z} -> :step
      path =~ ~r{(?:\A|/)\.koba/} -> :koba
      true -> :mise
    end
  end

  defp does(:workflow, _path, text) do
    name = name(text)
    starts = for {word, said} <- @triggers, text =~ ~r/(?<![\w-])#{word}(?![\w-])/, do: said
    # The longer word has the shorter one in it.
    starts =
      if "a pull request, with the rights of the main branch" in starts,
        do: starts -- ["a pull request"],
        else: starts

    [
      "A workflow of GitHub Actions" <> if(name, do: " with the name \"#{name}\".", else: "."),
      starts != [] && "It starts after: #{Enum.join(starts, ", ")}.",
      work(text)
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" ")
  end

  defp does(:github, path, _text) do
    cond do
      path =~ ~r/CODEOWNERS\z/ -> "It says who must review a change of each file."
      path =~ ~r/dependabot\.ya?ml\z/ -> "It lets Dependabot open pull requests for dependencies."
      true -> "A file of GitHub that changes how the repository works."
    end
  end

  defp does(:step, path, text) do
    [_, number] = Regex.run(~r{steps/(\d+)\.md\z}, path)
    step = String.to_integer(number)
    name = Progress.steps() |> List.keyfind(step, 0, {step, ""}) |> elem(1)

    "The instructions of step #{step}, #{name}, for the agents in this repository." <>
      if(text =~ ~r/^program:/m, do: " It names a program that Koba runs in this step.", else: "")
  end

  defp does(:koba, _path, _text), do: "A rule of Koba for this repository. The agents obey it."

  defp does(:mise, _path, _text),
    do: "The tasks and the tools of `mise`. The checks of step 9 run these tasks."

  # What the jobs do, from words that only such a job has.
  defp work(text) do
    said =
      [
        {~r{docker/build-push-action|docker (?:buildx )?(?:build|push)|ghcr\.io},
         "builds or publishes images"},
        {~r{action-gh-release|gh release create|softprops}, "makes a release"},
        {~r{deploy}i, "deploys"},
        {~r{mix test|npm test|pytest|go test|flutter test|mise run verify}, "runs tests"}
      ]
      |> Enum.filter(fn {rule, _} -> text =~ rule end)
      |> Enum.map(&elem(&1, 1))

    if said != [], do: "Koba found these words in it: it #{Enum.join(said, ", ")}."
  end

  defp without(:workflow, _path, %{new?: true, text: text}) do
    name = name(text) || "this workflow"
    "The workflow \"#{name}\" does not exist then, and nothing that it does runs on GitHub."
  end

  defp without(:workflow, _path, _change),
    do:
      "The workflow stays as it is on the main branch. What this change adds to it does not run."

  defp without(:step, _path, %{new?: true}),
    do: "The step has no instructions of this repository then, and the text of Koba applies."

  defp without(:step, _path, _change), do: "The step keeps its instructions of the main branch."

  defp without(:mise, _path, _change),
    do:
      "The tasks stay as they are on the main branch. A task that this ticket adds does not exist then."

  defp without(_kind, _path, %{new?: true}), do: "The file does not exist then."
  defp without(_kind, _path, _change), do: "The file stays as it is on the main branch."

  defp name(text) do
    case Regex.run(~r/^name:[ \t]*["']?([^"'\n#]+)/m, text) do
      [_, name] -> String.trim(name)
      _ -> nil
    end
  end

  # The first attempt that names the file in its result.
  defp since(path, attempts) do
    first =
      Enum.find(attempts, fn attempt ->
        not attempt.old and is_map(attempt.handoff) and path in (attempt.handoff["files"] || [])
      end)

    case first do
      nil ->
        "No step names this file in its result."

      attempt ->
        day = attempt.finished_at || attempt.started_at

        "Step #{attempt.step} changed it first" <>
          if(day, do: ", on #{Date.to_iso8601(DateTime.to_date(day))}.", else: ".")
    end
  end

  @doc """
  The rights that the text of a workflow asks for, in the words of the owner. It reads each `permissions:`
  part, and each secret that the text names.
  """
  def rights(text) do
    lines = String.split(text, "\n")

    asked =
      lines
      |> Enum.with_index()
      |> Enum.flat_map(fn {line, index} ->
        case Regex.run(~r/^(\s*)permissions:[ \t]*(.*)$/, line) do
          [_, indent, value] ->
            permissions(String.trim(value), indent, Enum.drop(lines, index + 1))

          _ ->
            []
        end
      end)

    secrets =
      ~r/secrets\.([A-Za-z0-9_]+)/
      |> Regex.scan(text)
      |> Enum.map(fn [_, name] -> "It uses the secret #{name}." end)

    rights = Enum.uniq(asked ++ secrets)

    if asked == [],
      do: ["It names no rights, so it has the default rights of the repository." | rights],
      else: rights
  end

  defp permissions("write-all", _indent, _lines),
    do: ["It can write to all parts of the repository."]

  defp permissions("read-all", _indent, _lines), do: ["It can read all parts of the repository."]
  defp permissions("{}", _indent, _lines), do: ["It has no rights."]

  defp permissions(_value, indent, lines) do
    lines
    |> Enum.take_while(&(&1 =~ ~r/^\s*$/ or indent(&1) > String.length(indent)))
    |> Enum.flat_map(fn line ->
      case Regex.run(~r/^\s*([a-z-]+):[ \t]*["']?(read|write|none)/, line) do
        [_, key, "write"] -> ["It can #{@rights[key] || "write #{key}"}."]
        [_, key, "read"] -> ["It can read #{key}."]
        _ -> []
      end
    end)
  end

  defp indent(line), do: String.length(line) - String.length(String.trim_leading(line))

  # The new text of each file, as far as the difference shows it, and if the file is new.
  defp changes(diff) do
    ~r/^diff --git /m
    |> Regex.split(diff, trim: true)
    |> Map.new(fn part ->
      [head | lines] = String.split(part, "\n")
      path = head |> String.split(" b/") |> List.last()
      body = Enum.drop_while(lines, &(not String.starts_with?(&1, "@@")))

      text =
        body
        |> Enum.reject(&String.starts_with?(&1, ["-", "@@", "\\"]))
        |> Enum.map_join("\n", &String.slice(&1, 1..-1//1))

      {path, %{new?: Enum.any?(lines, &String.starts_with?(&1, "new file mode")), text: text}}
    end)
  end
end
