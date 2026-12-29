# The tests of `runner_test.exs` again, with durable steps. This file reads them from there, so a new test
# always runs in both modes. See `docs/specs/k91-durable-tests.md`.
file = Path.join(__DIR__, "runner_test.exs")

{:defmodule, _, [{:__aliases__, _, [:Koba, :RunnerTest]}, [do: body]]} =
  file |> File.read!() |> Code.string_to_quoted!(file: file)

Code.compile_quoted(
  quote do
    defmodule Koba.RunnerDurableTest do
      use ExUnit.Case, async: false
      @moduletag durable: true

      unquote(body)
    end
  end,
  file
)
