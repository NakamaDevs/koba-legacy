defmodule Koba.Flow.Pause do
  @moduledoc """
  A run waits, for example for an answer of the owner. Jido keeps the wait, and one Signal ends it. See
  `docs/specs/k48-durable-steps.md`.
  """
  use Jido.Flow, name: "koba_pause"

  flow do
    await("go", event: "koba.run.go", match: %{run: input(:run), turn: input(:turn)})
    output(result("go"))
  end
end
