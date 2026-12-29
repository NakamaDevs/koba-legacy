defmodule Koba.DurableFixture do
  @moduledoc """
  A synthetic Flow for the proof of `Jido.Durable`. Each part writes one line to a file, so a test can
  count how often it ran. The second part waits while the file `hold` is in the folder.
  """
  use Jido.Flow, name: "koba_durable_fixture"

  flow do
    step "first", folder <- input(:folder) do
      Koba.DurableFixture.log(folder, "first")
      {:ok, %{folder: folder}}
    end

    step "second", folder <- result("first", :folder) do
      Koba.DurableFixture.log(folder, "second")
      Koba.DurableFixture.hold(folder)
      {:ok, %{folder: folder}}
    end

    await("answer",
      event: "koba.test.answer",
      match: %{folder: result("second", :folder)}
    )

    step "last", answer <- result("answer") do
      Koba.DurableFixture.log(answer.folder, "last")
      {:ok, %{answer: answer.text}}
    end

    output(result("last"))
  end

  def log(folder, line), do: File.write!(Path.join(folder, "log"), line <> "\n", [:append])
  def lines(folder), do: folder |> Path.join("log") |> File.read!() |> String.split()

  def hold(folder) do
    if File.exists?(Path.join(folder, "hold")) do
      receive do: (:never -> :ok), after: (20 -> hold(folder))
    end
  end
end
