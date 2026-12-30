defmodule Koba.Work.Problem do
  @moduledoc """
  Groups the failures of a run. Each group is one problem: the same step, the same class, the same cause
  and the same revision. It reads the attempts that it gets, and it writes nothing.

  A class says who or what can end the failure:

    * `"infrastructure"` - a wait for a computer, an account, a limit or a program that gave no sign
    * `"test"` - a check or a review found a defect in the change
    * `"evidence"` - the step ended, and its evidence is not complete
    * `"owner"` - only the owner can decide
    * `"unknown"` - Koba does not know if the operation did its work. Koba never does it again by itself
  """

  alias Koba.Work.Attempts

  @classes ~w(infrastructure test evidence owner unknown)
  @good ~w(done nothing_to_do not_needed)
  # A sign of a wait for a computer or an account in the last words of an attempt.
  @waits ~r/rate limit|overloaded|timed? ?out|connection|network|no space|disk|did not answer|does not answer|gave no sign|not reachable|unavailable|temporar|ECONN|EPIPE|killed|out of memory|lost|worked for \d+/i
  # Koba looked for the walkthrough of the step. The file is not there, or it is not correct (#126).
  @walkthrough ~r/\AThe walkthrough \S+ is (?:missing|not correct)\./
  # The words of an agent that say that a test or a check is red.
  @red ~r/\b(?:tests?|checks?|verify\S*)\b[^.]*\b(?:fail\w*|red)\b|\b(?:fail\w*|red)\b[^.]*\b(?:tests?|checks?)\b/i
  # The parts of the time without a new line, after which the page says that the step is quiet.
  @early 3

  @type t :: %{
          repository: String.t(),
          revision: String.t() | nil,
          step: pos_integer(),
          check: String.t(),
          class: String.t(),
          cause: String.t(),
          first: map(),
          latest: map(),
          count: pos_integer(),
          state: String.t(),
          next: String.t()
        }

  def classes, do: @classes

  @doc "The class of the failure of one attempt, or nil when the attempt is no failure."
  def class(%{state: state}) when state in ["starting", "working" | @good], do: nil
  def class(%{state: "handed_over"}), do: nil

  def class(%{state: "stopped"}), do: "owner"

  # A person, an account limit, or a program that waits for another system.
  # Koba holds a program that did not end, because it does not know what the program did (#126).
  def class(%{state: "waits"} = attempt) do
    cond do
      (attempt.proof || %{})["recovery_hold"] == true -> "unknown"
      attempt.resume_at -> "infrastructure"
      true -> "owner"
    end
  end

  def class(%{state: "returned"} = attempt) do
    case missing(attempt)["name"] do
      name when name in ~w(control results person) -> "owner"
      _ -> "evidence"
    end
  end

  def class(%{state: "base"}), do: "infrastructure"
  def class(%{state: "changes_needed"}), do: "test"

  def class(%{state: "failed"} = attempt) do
    proof = attempt.proof || %{}
    message = attempt.message || ""

    cond do
      proof["refused"] == true -> "owner"
      proof["rex_launch"] in ~w(pending unknown) or proof["effect"] == "unknown" -> "unknown"
      proof["stuck"] == true -> "infrastructure"
      attempt.unanswered_at != nil -> "unknown"
      attempt.kind == "program" and is_integer(proof["status"]) -> "test"
      # Before the signs of a wait, because the text of the form can have one of their words.
      message =~ @walkthrough -> "evidence"
      message =~ @waits -> "infrastructure"
      attempt.kind == "program" -> "test"
      # The agent ended with a handoff, so its result is known: it says that a test or a check is red.
      (attempt.handoff || %{})["result"] == "failed" and message =~ @red -> "test"
      true -> "unknown"
    end
  end

  def class(_attempt), do: nil

  @doc """
  A short text that is the same for two reports of the same failure. Numbers, digests and times are not a
  part of it, so a second run of the same check gives the same cause.
  """
  def cause(attempt) do
    proof = attempt.proof || %{}

    text =
      cond do
        name = missing(attempt)["name"] -> "missing #{name}"
        is_list(proof["programs"]) and proof["programs"] != [] -> failed_program(proof)
        true -> attempt.message || attempt.state
      end

    text
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/\b[0-9a-f]{7,64}\b/, "")
    |> String.replace(~r/\d+/, "")
    |> String.replace(~r/[^a-z ]+/, " ")
    |> String.split()
    |> Enum.take(12)
    |> Enum.join(" ")
  end

  # The first program of the step that did not end with 0.
  defp failed_program(proof) do
    failed =
      Enum.find(proof["programs"], fn program ->
        is_map(program) and program["status"] not in [nil, 0]
      end)

    case failed do
      %{"name" => name} -> "program #{name}"
      %{"program" => name} -> "program #{name}"
      _ -> "status #{proof["status"]}"
    end
  end

  defp missing(attempt) do
    case (attempt.proof || %{})["missing"] do
      [%{} = first | _] -> first
      _ -> %{}
    end
  end

  @doc "The revision that the attempt saw, or nil."
  def revision(attempt) do
    handoff = attempt.handoff || %{}
    proof = attempt.proof || %{}
    handoff["commit"] || proof["commit"] || proof["revision"]
  end

  @doc "All problems of a run, the newest one first. A problem that a later good attempt ended is closed."
  @spec groups(struct(), [struct()]) :: [t()]
  def groups(run, attempts) do
    attempts = Enum.reject(attempts, & &1.old)

    attempts
    |> Enum.filter(&class/1)
    |> Enum.group_by(&key/1)
    |> Enum.map(fn {{step, class, cause, revision}, group} ->
      first = List.first(group)
      latest = List.last(group)
      closed? = closed?(latest, attempts)

      %{
        repository: run.repository,
        revision: revision,
        step: step,
        check: check(latest),
        class: class,
        cause: cause,
        first: evidence(first),
        latest: evidence(latest),
        count: length(group),
        state: if(closed?, do: "closed", else: "open"),
        next: if(closed?, do: "Nothing. A later attempt ended this problem.", else: next(class))
      }
    end)
    |> Enum.sort_by(& &1.latest.position, :desc)
  end

  @doc "The one problem that stops the run now, or nil."
  def current(run, attempts) do
    last = attempts |> Enum.reject(& &1.old) |> List.last()

    if last && class(last) do
      found = key(last)
      Enum.find(groups(run, attempts), &({&1.step, &1.class, &1.cause, &1.revision} == found))
    end
  end

  defp key(attempt), do: {attempt.step, class(attempt), cause(attempt), revision(attempt)}

  # A later attempt of the same step that ended well, and that is the result of the step.
  defp closed?(latest, attempts) do
    Enum.any?(attempts, fn attempt ->
      attempt.step == latest.step and attempt.position > latest.position and
        attempt.kind != "fix" and attempt.state in @good
    end)
  end

  defp check(attempt) do
    name =
      Koba.Tickets.Progress.steps() |> List.keyfind(attempt.step, 0, {nil, "Step"}) |> elem(1)

    missing = missing(attempt)["name"]
    if missing, do: "#{name}: #{missing}", else: name
  end

  defp evidence(attempt) do
    %{
      attempt_id: attempt.id,
      position: attempt.position,
      attempt: attempt.attempt,
      kind: attempt.kind,
      state: attempt.state,
      message: attempt.message,
      revision: revision(attempt),
      at: attempt.finished_at || attempt.started_at
    }
  end

  @doc "What comes next for a problem of this class."
  def next("infrastructure"),
    do: "Koba waits and starts the step again. No correction is necessary."

  def next("test"), do: "Koba corrects the change and runs the failed check again."
  def next("evidence"), do: "Koba goes back to the step that makes the missing evidence."
  def next("owner"), do: "Give your decision. Koba does not decide this."

  def next("unknown"),
    do: "Look at the result first. Koba does not do this operation again by itself."

  @doc "The name of a class for a page."
  def class_text("infrastructure"), do: "Wait for a computer or an account"
  def class_text("test"), do: "Failed check"
  def class_text("evidence"), do: "Missing evidence"
  def class_text("owner"), do: "Decision of the owner"
  def class_text("unknown"), do: "Result not known"

  @doc "How many failures of the same cause this step had since it last ended well, the last one included."
  def repeats(last, attempts) do
    found = {class(last), cause(last)}

    attempts
    |> Enum.reverse()
    |> Enum.take_while(&(&1.step == last.step))
    |> Enum.count(
      &(&1.kind == last.kind and &1.state == "failed" and {class(&1), cause(&1)} == found)
    )
  end

  @doc "The cost of all corrections of a run, in dollars at the prices of the API."
  def correction_cost(attempts),
    do: attempts |> Enum.filter(&(&1.kind == "fix")) |> Enum.map(&(&1.cost || 0.0)) |> Enum.sum()

  @doc """
  The highest cost of the corrections of one ticket, in dollars, or nil for no limit. The setting is
  `config :koba, :correction_cost`.
  """
  def cost_limit, do: Application.get_env(:koba, :correction_cost, 25.0)

  @doc """
  An early sign from the pulse and the progress of an open attempt, before a limit ends it. `limits` has the
  seconds `:silent` and `:attempt`. It gives `:working`, `:quiet` when the attempt gave no new line for a part
  of its time, `:slow` when it used most of its time, or `:lost` when the watch itself did not look.
  """
  def early(attempt, limits, now \\ DateTime.utc_now()) do
    whole = max(attempt.limit || 0, limits.attempt)

    cond do
      not Attempts.open?(attempt) -> :ended
      attempt.resume_at != nil -> :working
      attempt.watched_at == nil -> :working
      DateTime.diff(now, attempt.watched_at) > limits.silent -> :lost
      attempt.quiet * @early >= limits.silent -> :quiet
      attempt.worked * 4 >= whole * 3 -> :slow
      true -> :working
    end
  end

  @doc "The text of an early sign for a page, or nil."
  def early_text(:quiet, attempt),
    do:
      "The step gave no new line for #{minutes(attempt.quiet)}. Koba ends it when this continues."

  def early_text(:slow, attempt),
    do: "The step works for #{minutes(attempt.worked)}. This is most of its time."

  def early_text(:lost, _attempt),
    do: "Koba did not look at this step for some time. Its state is possibly old."

  def early_text(_sign, _attempt), do: nil

  defp minutes(seconds) when seconds >= 120, do: "#{div(seconds, 60)} minutes"
  defp minutes(seconds), do: "#{seconds} seconds"

  @doc "The problem with the fields that the API and the pages show, or nil."
  def view(nil), do: nil

  def view(problem) do
    problem
    |> Map.put(:class_text, class_text(problem.class))
    |> Map.update!(:first, &Map.drop(&1, [:attempt_id]))
    |> Map.update!(:latest, &Map.drop(&1, [:attempt_id]))
  end
end
