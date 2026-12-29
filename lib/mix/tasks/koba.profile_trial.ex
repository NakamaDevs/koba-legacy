defmodule Mix.Tasks.Koba.ProfileTrial do
  @shortdoc "Compares synthetic interrupted model work"
  use Mix.Task

  @impl true
  def run(["--demo"]) do
    Mix.Task.run("app.start")
    id = "demo-" <> Ecto.UUID.generate()
    input = %{revision: "synthetic-v1", operations: 4, budget: 8, interruption: :stopped}

    case Koba.Work.ProfileTrial.run(id, input) do
      {:ok, report} ->
        Mix.shell().info("Synthetic trial; no model or Pi Durable runtime was used.")
        Mix.shell().info(Jason.encode!(report, pretty: true))

      {:error, reason} ->
        Mix.raise("Trial failed: #{inspect(reason)}")
    end
  end

  def run(_), do: Mix.raise("Use mix koba.profile_trial --demo")
end
