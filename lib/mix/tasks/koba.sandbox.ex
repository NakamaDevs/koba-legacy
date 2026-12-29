defmodule Mix.Tasks.Koba.Sandbox do
  @shortdoc "Compares synthetic solutions without starting a guest"
  use Mix.Task

  @impl true
  def run(["--demo"]) do
    Mix.Task.run("compile")
    report = Koba.Sandbox.demo()
    Mix.shell().info("Synthetic local process. No guest or real storage.")
    Mix.shell().info("Ticket #{report.ticket} · #{report.reason} · no automatic winner")

    for row <- report.summaries do
      m = row.measurements

      Mix.shell().info("#{row.candidate.id} · #{row.passed}/#{row.trials} checks passed")

      if m.warm_us do
        Mix.shell().info(
          "  Setup #{m.cold_us.median} us · first #{m.first_us.median} us · warm #{m.warm_us.median} us"
        )

        Mix.shell().info(
          "  Warm range #{m.warm_us.min}–#{m.warm_us.max} us · check #{m.test_us.median} us"
        )
      end
    end
  end

  def run(_), do: Mix.raise("Use mix koba.sandbox --demo")
end
