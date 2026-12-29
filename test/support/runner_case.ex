defmodule Koba.RunnerCase do
  @moduledoc """
  The database for a test of the runner. The tag `durable`, or `KOBA_TEST_DURABLE=1`, gives durable steps and committed
  writes. Without them, a test has the sandbox. See `docs/specs/k91-durable-tests.md`.
  """
  use ExUnit.CaseTemplate

  using do
    quote do
      import Ecto.Query
    end
  end

  setup tags do
    if tags[:durable] || Application.get_env(:koba, :durable_steps) do
      # The tables get empty last, after the end of all processes of the test.
      Koba.StepsFixture.committed!()
      Koba.StepsFixture.durable_steps!()
    else
      Koba.DataCase.setup_sandbox(tags)
    end

    :ok
  end
end
