defmodule Mix.Tasks.Koba.Recovery do
  @shortdoc "Show a local example of computer recovery"
  @moduledoc """
  Run a synthetic service restart with one retry and a final probe.

      mix koba.recovery --demo

  The example uses no database or network. It does not start Koba.
  """
  use Mix.Task

  alias Koba.Computers.{Computer, Recovery}

  @impl true
  def run(["--demo"]) do
    computer = %Computer{id: "demo", state: nil}
    now = ~U[2026-12-29 10:00:00Z]
    failed = {computer.id, now, {:failed, :service}}

    evidence = %{
      route: {computer.id, now, :reachable},
      health: failed,
      supervisor: failed,
      runs: {computer.id, now, :idle}
    }

    report = Recovery.simulate(computer, [], now, evidence, %{service: true}, :retry)
    Mix.shell().info("Synthetic recovery\n" <> Jason.encode!(report, pretty: true))
  end

  def run(_), do: Mix.raise("Use mix koba.recovery --demo.")
end
