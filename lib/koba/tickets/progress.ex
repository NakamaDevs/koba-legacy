defmodule Koba.Tickets.Progress do
  @moduledoc """
  The step of a ticket, from 1 (backlog) to 20 (published and reported).

  The board status gives the step when it names one. For the other statuses, an open
  pull request gives it, then the local work, and then the stage of the merged work. See
  `docs/specs/k4-steps.md`, `docs/specs/k11-flow.md`, and
  `docs/specs/k39-correct-ticket-states.md`.
  """

  alias Koba.Flow
  alias Koba.Tickets.Finding

  @names [
    "Backlog",
    "Triage",
    "Requirements and spec",
    "Questions",
    "Plan",
    "Started",
    "Tests and code",
    "Committed on a branch",
    "Local checks",
    "Review",
    "Corrections",
    "Push to main",
    "On main",
    "Automated tests",
    "Test by a person",
    "Release",
    "Deploy",
    "Store approval",
    "Acceptance on the real system",
    "Published and reported"
  ]
  @steps Enum.with_index(@names, &{&2 + 1, &1})

  @by_status %{
    "Needs spec" => 3,
    "Awaiting decision" => 4,
    "Account setup" => 4,
    "Budget approval" => 4,
    "In review" => 10,
    "Push queue" => 12,
    "Automated testing" => 14,
    "Manual testing" => 15,
    "Awaiting release" => 16,
    "Awaiting deploy" => 17,
    "Deploy hold" => 17,
    "Approval process" => 18,
    "In QA" => 19,
    "Done" => 20
  }

  # These can occur at each step.
  @no_step [
    "In Progress",
    "Stale",
    "Blocked",
    "Waiting on issue",
    "Testing block",
    "Machine block",
    "Runner block",
    "Quarantine",
    "Credential lock",
    "Permission block"
  ]

  @statuses Map.keys(@by_status) ++ ["Todo" | @no_step]

  def steps, do: @steps

  @doc "The board statuses that Koba knows."
  def statuses, do: @statuses

  @doc """
  `work` is the local work of the ticket, from `Koba.Workspace.Local.ticket_work/4`.
  `place` is how far its merged work is, from `Koba.Flow`, or nil. `pulls` are its pull
  requests, from `Koba.Pulls.of/3`.
  """
  def at(status, work, place, pulls \\ [])

  def at(status, _work, _place, _pulls) when is_map_key(@by_status, status),
    do: step(@by_status[status], "The board status is #{status}.")

  # A commit on main can only mention a ticket that nobody started.
  def at("Todo", work, _place, pulls) do
    evidence(work, nil, pulls) ||
      step(1, "The board status is Todo, and there is no local work.")
  end

  def at(nil, work, place, pulls) do
    evidence(work, place, pulls) ||
      step(1, "The ticket has no board status, and Git shows no work for it.")
  end

  def at(status, work, place, pulls) when status in @no_step do
    evidence(work, place, pulls) ||
      step(6, "The board status is #{status}, and Git shows no commit yet.")
  end

  def at(_status, _work, _place, _pulls), do: nil

  @doc """
  The finding of a ticket. When its text and its board give no state, the evidence of the step
  gives it. Without evidence, the state stays unknown.
  """
  def finding(%Finding{state: :unknown} = finding, status, work, place, pulls)
      when status in [nil, "In Progress"] do
    case evidence(work, place, pulls) do
      nil ->
        finding

      step ->
        pull = pulls |> open() |> List.first()

        %Finding{
          state: state(step.number),
          waiting_for: wait(step.number),
          rule: "work_evidence",
          quote: step.reason,
          source_url: pull && pull.url,
          since: pull && pull.at
        }
    end
  end

  def finding(finding, _status, _work, _place, _pulls), do: finding

  @doc "The state of a ticket whose work is at this step."
  def state(step) when step in 1..5, do: :clarifying
  def state(step) when step in 6..9, do: :building
  def state(step) when step in 10..14, do: :verifying
  def state(step) when step in 16..18, do: :releasing
  def state(_step), do: :accepting

  @doc "Who has the next action at a step of the acceptance: a person in step 15, a check in step 19."
  def wait(15), do: :person
  def wait(19), do: :check
  def wait(_step), do: nil

  defp evidence(work, place, pulls),
    do: pulls |> open() |> from_pulls() || from_work(work) || merged(place)

  # The drafts first, because the slowest part decides.
  defp open(pulls) do
    {drafts, ready} =
      pulls
      |> Enum.filter(&(&1.state in [:open, :stuck, :draft]))
      |> Enum.split_with(&(&1.state == :draft))

    drafts ++ ready
  end

  defp from_pulls([]), do: nil

  defp from_pulls([%{state: :draft} | _] = pulls) do
    drafts = Enum.filter(pulls, &(&1.state == :draft))
    step(8, named(drafts, "is a draft", "are drafts"))
  end

  defp from_pulls(pulls),
    do: step(10, named(pulls, "is ready for review", "are ready for review"))

  defp named([pull], one, _many), do: "The pull request #{name(pull)} #{one}."

  defp named(pulls, _one, many),
    do: "The pull requests #{Enum.map_join(pulls, ", ", &name/1)} #{many}."

  defp name(pull) do
    signs = Enum.join(pull.reasons ++ pull.signs, ", ")
    "#{pull.repository} ##{pull.number}" <> if(signs == "", do: "", else: " (#{signs})")
  end

  defp merged(nil), do: nil

  defp merged(place) do
    what =
      case place.from do
        :pulls -> "The merged work is #{Flow.text(place)}"
        :commits -> "A commit that names this ticket is #{Flow.text(place)}"
      end

    case place.kind do
      :production -> step(19, "#{what}, and no local work is left.")
      :main -> step(13, "#{what}, and no local work is left.")
      _ -> step(12, "#{what}, and not on the main branch yet.")
    end
  end

  defp from_work(work) do
    commits = work |> Enum.map(& &1["commits"]) |> Enum.sum()
    changes = work |> Enum.map(& &1["changes"]) |> Enum.sum()

    cond do
      commits > 0 -> step(8, "Local branches have #{count(commits, "commit")} not merged yet.")
      changes > 0 -> step(7, "A worktree has #{count(changes, "changed file")}.")
      true -> nil
    end
  end

  defp count(1, word), do: "1 #{word}"
  defp count(number, word), do: "#{number} #{word}s"

  @doc "The step with this number, and why the ticket is there."
  def step(number, reason),
    do: %{number: number, name: Enum.at(@names, number - 1), reason: reason}
end
