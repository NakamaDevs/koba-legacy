defmodule Koba.Work.SecondReview do
  @moduledoc """
  The second reviewer of step 10. After a review without an open finding, a new session tries to break
  the change. It can only read. Another session then repeats each fault, and only a fault that occurs
  again goes to the corrections. A rule of this module decides by risk and by size if the second reviewer
  runs. It reads and writes nothing. See `docs/specs/k23-steps-to-the-end.md`.
  """

  alias Koba.Work.Lines

  @good ~w(done nothing_to_do changes_needed)
  # After so many second reviews of one run, the next change does not get one.
  @most 2
  # With fewer changed lines of code and tests than this, and no file with a risk, the first review is enough.
  @small 40
  # A fault in these files costs more than a second session.
  @risk ~r{migrat|auth|secret|token|password|passkey|permission|credential|session|payment|billing|\.github/|deploy|(?:\A|/)config/|priv/work/|\.sql\z}i

  @doc """
  If the second reviewer runs now. `attempts` are in their order, and the last one is a review without an
  open finding. A change of only texts and documents is small, and it does not need it.
  """
  def needed?(attempts) do
    counted = Enum.reject(attempts, & &1.old)
    done = Enum.count(counted, &(role(&1) == "break" and &1.state in @good))

    with true <- done < @most,
         %{proof: %{"review" => %{"files" => %{} = files} = review}} = first <- first(counted),
         false <- seen?(counted, files) do
      names = Map.keys(files)
      work = Enum.reject(names, &(Lines.group(&1) == :other))

      cond do
        work == [] -> false
        match?(%{"data" => %{"destroys" => true}}, first.handoff) -> true
        Enum.any?(names, &(&1 =~ @risk)) -> true
        true -> size(review["lines"], work) >= @small
      end
    else
      _ -> false
    end
  end

  # A second review already read exactly these files.
  defp seen?(counted, files) do
    Enum.any?(
      counted,
      &(role(&1) == "break" and &1.state in @good and
          match?(%{"review" => %{"files" => ^files}}, &1.proof))
    )
  end

  # Without a count, an older program made the digests, and each change of code is large enough.
  defp size(%{} = lines, work) do
    for file <- work, [added, removed] <- [lines[file] || [0, 0]], reduce: 0 do
      sum -> sum + added + removed
    end
  end

  defp size(_lines, _work), do: @small

  @doc "The newest first review that counts: a session of step 10 without a role."
  def first(attempts) do
    attempts
    |> Enum.filter(
      &(&1.step == 10 and &1.kind == "claude" and role(&1) == nil and not &1.old and
          &1.state in @good and is_map(&1.handoff))
    )
    |> List.last()
  end

  def role(attempt), do: Map.get(attempt, :role)

  @doc "The words for the session that tries to break the change. `folder` has the file with the difference."
  def break_words(attempts) do
    """
    You are the second reviewer. The first review found no open defect. Try to break the change: does it make
    sense, and does it work? Look for an input, an order of events, a state, or a missing case that makes it
    fail. Read the difference in the file `change.diff` in the folder of this attempt, which the end of this
    message names, and read the code around it.

    You can only read. You have no tool that writes or runs a command, no connector, and no secret. So give
    each fault as a finding with `open` true, the file, and in `text` the exact case that breaks it. Another
    session repeats each fault before it returns work, so a case that nobody can repeat helps nobody. Do not
    give a finding that is only about style, names, or the form of the text.

    #{same(attempts)}\
    """
  end

  @doc "The words for the session that repeats each fault of the second reviewer."
  def verify_words(attempts) do
    """
    A second reviewer tried to break this change, and its findings are in the parts of step 10 below. Verify
    each one before it returns work. Make the fault occur: run a command, or write a test in your scratch
    folder. Do not change a file of the repository, and do not correct the fault.

    Give each finding again in your result:
    - The fault occurred: `open` true, and in `repeat` the command or the steps and what you saw.
    - You could not repeat it: `open` false, and in `reason` why. It stays in the list for the owner.
    - It is only about style: leave it out.

    #{same(attempts)}\
    """
  end

  # The gate reads `data` from the newest result of step 10, so these sessions give it again.
  defp same(attempts) do
    case first(Enum.reject(attempts, & &1.old)) do
      %{handoff: handoff} ->
        kept = Map.take(handoff, ~w(data growth))

        "Give these parts in your result exactly as the first review gave them: #{Jason.encode!(kept)}"

      nil ->
        "Give `data` for the full ticket."
    end
  end
end
