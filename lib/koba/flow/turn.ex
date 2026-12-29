defmodule Koba.Flow.Turn do
  @moduledoc """
  One turn of a run as a durable Flow: Koba decides, does one attempt, and says what comes next. Jido saves
  the result of each part before the next one starts. A part that did not end runs again after a stop of
  Koba, so each part first looks at what is there. See `docs/specs/k48-durable-steps.md`.
  """
  use Jido.Flow, name: "koba_turn"

  alias Koba.Flow.Parts

  flow do
    step "decide", turn <- input() do
      {:ok, Parts.decide(turn)}
    end

    step "work", decided <- result("decide") do
      {:ok, Parts.work(decided)}
    end

    step "outcome", worked <- result("work") do
      {:ok, Parts.outcome(worked)}
    end

    output(result("outcome"))
  end
end
