defmodule Koba.Work.StepsPattern do
  @moduledoc """
  The fixed names of the 20 steps of Koba, their phases, and the patterns that a repository can start
  from. See `docs/specs/k40-steps-of-a-repository.md`.

  The number of a step of Koba stays its number in the code. A page shows the place in the list of the
  repository, and not this number.
  """

  alias Koba.Tickets.Progress

  # The name, the number of today, and the phase.
  @steps [
    {"backlog", 1, "plan"},
    {"triage", 2, "plan"},
    {"spec", 3, "plan"},
    {"questions", 4, "plan"},
    {"plan", 5, "plan"},
    {"start", 6, "build"},
    {"code", 7, "build"},
    {"commit", 8, "build"},
    {"checks", 9, "check"},
    {"review", 10, "check"},
    {"corrections", 11, "check"},
    {"push", 12, "deliver"},
    {"on-main", 13, "deliver"},
    {"tests", 14, "accept"},
    {"acceptance", 15, "accept"},
    {"release", 16, "deliver"},
    {"deploy", 17, "deliver"},
    {"store", 18, "deliver"},
    {"production", 19, "accept"},
    {"report", 20, "accept"}
  ]

  @phases ~w(plan build check deliver accept)
  @kinds ~w(program program_then_claude claude person)

  # A step that pushes, merges, releases, or deploys, and the steps that give its evidence.
  @acts ~w(push release deploy)
  @evidence ~w(spec commit checks review)

  # What each pattern leaves out of the 20 steps.
  @patterns %{
    "application" => [],
    "website" => ~w(store),
    "library" => ~w(deploy store production),
    "mobile" => ~w(deploy),
    "documents" =>
      ~w(backlog triage questions plan corrections on-main tests acceptance release deploy store production report)
  }

  @by_name Map.new(@steps, fn {name, number, _} -> {name, number} end)
  @by_number Map.new(@steps, fn {name, number, _} -> {number, name} end)
  @phase Map.new(@steps, fn {name, _, phase} -> {name, phase} end)

  def phases, do: @phases
  def kinds, do: @kinds
  def patterns, do: @patterns |> Map.keys() |> Enum.sort()
  def acting, do: @acts
  def evidence_steps, do: @evidence

  @doc "The number of a step of Koba, or nil for another name."
  def number(name), do: @by_name[name]

  @doc "The fixed name of a step of Koba, or nil for a step that a repository added."
  def name(number), do: @by_number[number]

  def phase(name), do: @phase[name]

  @doc "The kind of a step of Koba, in the words of the file."
  def kind(number) do
    case Koba.Work.Steps.kind(number) do
      :program -> "program"
      :program_first -> "program_then_claude"
      :owner -> "person"
      :claude -> "claude"
    end
  end

  @doc "The steps of a pattern, in their order, or nil for an unknown pattern."
  def list(pattern) do
    with removed when is_list(removed) <- @patterns[pattern] do
      titles = Map.new(Progress.steps())

      for {name, number, phase} <- @steps, name not in removed do
        %{
          "name" => name,
          "number" => number,
          "title" => titles[number],
          "phase" => phase,
          "kind" => kind(number),
          "acts" => name in @acts,
          "from" => "pattern #{pattern}"
        }
      end
    end
  end

  @doc "The words for a phase, for a list of many repositories."
  def phase_title("plan"), do: "Plan"
  def phase_title("build"), do: "Build"
  def phase_title("check"), do: "Check"
  def phase_title("deliver"), do: "Deliver"
  def phase_title("accept"), do: "Accept"
  def phase_title(_), do: "Not known"
end
