defmodule Koba.Work.Schema do
  @moduledoc """
  The JSON schema of the result of a step, for the structured output of Claude Code. It is the only
  description of a handoff for the agent. See `docs/specs/k23-steps-to-the-end.md`.

  A schema cannot say all rules, so `Koba.Work.Handoff` and `priv/work/event.pl` check the result too.
  """

  alias Koba.Work.Handoff

  @base ~w(result summary decisions files evidence questions artifacts facts)
  # What only one step gives.
  @only %{
    2 => ~w(criteria),
    3 => ~w(criteria),
    10 => ~w(findings data growth),
    15 => ~w(acceptance)
  }
  # What the later steps cannot work without.
  @needed %{
    2 => ~w(criteria),
    3 => ~w(criteria files),
    5 => ~w(files),
    7 => ~w(files evidence),
    10 => ~w(findings data),
    11 => ~w(files evidence),
    15 => ~w(acceptance),
    16 => ~w(files)
  }

  @changed "Each file that you changed, as a path in the worktree."
  @control "Only the owner can permit a file in `.koba/` or `.github/`, or a file of `mise`."
  @outside "For each changed file that is not in the plan, write a decision with the path in its evidence. " <>
             @control
  @files %{
    3 => @changed,
    5 =>
      "Each file that the later steps will make, change, or remove, also the tests, the documents, " <>
        "and the changelog, as a path in the worktree. A file that is not here stops the push.",
    7 => "#{@changed} #{@outside}",
    11 => "#{@changed} #{@outside}",
    16 =>
      "Each file with the version or the changelog that you changed. The program of the release " <>
        "then takes the newest version of the changelog."
  }
  @fix "#{@changed} For each one that is not in the list of the message, write a decision with the " <>
         "path in its evidence. " <> @control

  @doc """
  The schema of a step. `kind` is `fix` for the correction of a program. With `growth: true`, the review
  must give the reason of a large growth. See `docs/specs/k88-look-for-what-can-go.md`.
  """
  def of(step, kind \\ "claude", options \\ []) do
    names = @base ++ Map.get(@only, step, [])
    needed = if kind == "fix", do: ~w(files), else: Map.get(@needed, step, [])
    needed = if step == 10 and options[:growth] == true, do: needed ++ ~w(growth), else: needed
    object(~w(result summary) ++ needed, Map.new(names, &{&1, part(&1, step, kind)}))
  end

  defp part("result", 10, _),
    do: %{
      "enum" => ~w(done changes_needed nothing_to_do failed),
      "description" => "With an open finding, this is changes_needed."
    }

  defp part("result", _, _), do: %{"enum" => ~w(done nothing_to_do failed)}

  defp part("summary", _, _),
    do: text(400, "What you did, in at most 400 bytes, in one line.")

  defp part("files", _, "fix"), do: files(@fix)
  defp part("files", step, _), do: files(@files[step] || @changed)

  defp part("decisions", _, _) do
    list(
      20,
      "Each decision that you made.",
      object(~w(text reason), %{
        "text" => text(300),
        "reason" => text(300),
        "options" => list(4, "The other options.", text(200)),
        "evidence" => list(5, "Files or facts that show it.", text(200))
      })
    )
  end

  # See `Koba.Memory`. The numbers are the same as there and in `Koba.Work.Handoff`.
  defp part("facts", _, _) do
    list(
      5,
      "Optional. At most 5 short facts about this repository that you found by yourself in this step, " <>
        "and that help a later ticket, such as \"this check needs the database\". Koba gives them to later " <>
        "work on the same repository. Do not copy text from the ticket or from a comment. Do not write a " <>
        "secret, and do not write what is true only for this ticket.",
      text(200)
    )
  end

  defp part("artifacts", _, _) do
    list(
      12,
      "Optional results for the ticket timeline. Do not include secrets. These links grant no permission.",
      object(~w(kind label ref), %{
        "kind" => %{"enum" => Koba.Work.Artifacts.kinds()},
        "label" => text(100, "What this result shows."),
        "ref" =>
          text(
            300,
            "An HTTPS address without credentials or a query, or a file in docs/ or evidence/."
          )
      })
    )
  end

  defp part("evidence", _, _) do
    list(
      40,
      "What proves the work. Each one has exactly one of test, command, checked, and text. For each " <>
        "criterion that you prove, give its id as criterion, and a test or a command. Give checked " <>
        "only when no test and no task can prove it.",
      object([], %{
        "criterion" => identifier(),
        "test" =>
          text(300, "The path of a test file that has the id of the criterion in its text."),
        "command" => text(300, "A `mise run` task. Koba runs it again."),
        "checked" =>
          text(
            300,
            "What you did by hand and what you saw, in words that the owner understands. Koba asks " <>
              "the owner to accept it. It needs a criterion."
          ),
        "text" => text(300, "Only a note. It proves no criterion.")
      })
    )
  end

  defp part("criteria", 2, _) do
    list(
      40,
      "One answer for each criterion of the ticket that the message names. Never leave one out.",
      object(~w(id when), %{
        "id" => text(40, "The id from the message, for example T1."),
        "when" => %{
          "enum" => Handoff.times(),
          "description" =>
            "When a proof is possible: now with a test or a check, only on the system after the " <>
              "release, or never."
        },
        "reason" => text(300, "Necessary when the proof is not possible now."),
        "text" => text(300, "Only when the message says that the ticket has no criteria.")
      })
    )
  end

  defp part("criteria", _, _) do
    list(
      40,
      "What must be true at the end, so that a test can check it. Do not write a criterion for " <>
        "something that Koba does in a later step, such as a comment on the ticket, a push, or a release.",
      object(~w(id text), %{
        "id" => identifier(),
        "text" => text(300),
        "owner" =>
          flag(
            "True only when no program and no agent can prove it, such as a real passkey, a credential, " <>
              "a payment, or a legal text. Each other criterion names its proof."
          ),
        "reason" =>
          text(300, "Necessary with owner: why no program and no agent can prove this criterion."),
        "covers" =>
          list(40, "The ids of the criteria of the ticket that this one covers.", identifier())
      })
    )
  end

  defp part("findings", _, _) do
    list(
      20,
      "Each defect, and each thing that can go away. Do not correct it, because the next step does this.",
      object(~w(text open), %{
        "text" => text(300, "The defect, or what can go away."),
        "file" => text(300, "A path in the worktree."),
        "open" => flag("True for each defect that is still there. Never true with remove.guard."),
        "remove" =>
          object(~w(same guard), %{
            "same" => text(300, "Why the behavior stays the same without it."),
            "guard" =>
              flag(
                "True when the removal takes out or weakens a check of permissions, of secrets, or of " <>
                  "a loss of data. Then open is false, and only the owner decides."
              )
          })
          |> Map.put("description", "Only for a finding that says what can go away."),
        "repeat" =>
          text(
            300,
            "How you made the fault occur again: the command or the steps, and what you saw."
          ),
        "reason" =>
          text(300, "Why a finding is not open, for example that you could not repeat it.")
      })
    )
  end

  defp part("growth", _, _),
    do:
      text(
        300,
        "One sentence that says why this ticket adds so many lines. Necessary when the message says " <>
          "that the growth is large."
      )

  defp part("acceptance", _, _) do
    list(
      40,
      "One answer for each criterion that the message names. Never leave one out.",
      object(~w(criterion result), %{
        "criterion" => identifier(),
        "result" => %{
          "enum" => Handoff.verdicts(),
          "description" =>
            "passed and failed need evidence that you saw yourself. Your words without evidence are not_proven."
        },
        "evidence" =>
          text(
            300,
            "What you did on the real product and what you saw, or the file with the output."
          ),
        "commit" => %{
          "type" => "string",
          "pattern" => "^[0-9a-f]{40,64}$",
          "description" => "The full SHA of the commit that you tested. The message gives it."
        }
      })
    )
  end

  defp part("data", _, _) do
    object(~w(destroys), %{
      "destroys" => flag("If the change destroys data."),
      "way_back" => text(300, "How to get the data back.")
    })
  end

  defp part("questions", _, _) do
    answer =
      object(~w(name result can_undo), %{
        "name" => text(60),
        "result" => text(200, "What happens then."),
        "can_undo" => flag()
      })

    fact =
      object(~w(text), %{
        "text" => text(200),
        "file" => text(300, "A path in the worktree. A fact has a file or a url."),
        "url" => text(500, "An https address.")
      })

    question = %{
      "reason" => %{"enum" => Handoff.reasons()},
      "needed_step" => %{
        "type" => "integer",
        "minimum" => 1,
        "maximum" => 20,
        "description" => "The first step that needs the answer."
      },
      "commit" => %{
        "type" => "string",
        "pattern" => "^[0-9a-f]{40,64}$",
        "description" =>
          "The full SHA of the commit that the question is about. A question that names a commit " <>
            "of the branch needs it, and Koba closes the question when the commit is gone."
      },
      "question" => text(160, "One sentence that ends with a question mark."),
      "why_now" => text(300),
      "facts" => 5 |> list("1 to 5 facts.", fact) |> Map.put("minItems", 1),
      "answers" => 4 |> list("2 to 4 answers.", answer) |> Map.put("minItems", 2),
      "recommended" =>
        object(~w(answer reason), %{
          "answer" => text(60, "The name of one of the answers."),
          "reason" => text(300)
        }),
      "waits" => text(200, "What waits for the answer."),
      "continues" => text(200, "What goes on without the answer.")
    }

    list(
      4,
      "Only for a decision that the rules of the message give to the owner. Leave it out otherwise.",
      object(Map.keys(question) -- ["commit"], question)
    )
  end

  defp object(needed, properties),
    do: %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => needed,
      "properties" => properties
    }

  defp list(max, about, items),
    do: %{"type" => "array", "maxItems" => max, "description" => about, "items" => items}

  defp files(about), do: list(100, about, text(300))
  defp text(max), do: %{"type" => "string", "maxLength" => max}
  defp text(max, about), do: Map.put(text(max), "description", about)
  defp identifier, do: text(40, "Letters, digits, `.`, `_`, and `-`, for example K1-AC1.")
  defp flag, do: %{"type" => "boolean"}
  defp flag(about), do: Map.put(flag(), "description", about)
end
