defmodule Koba.DurableProofTest do
  @moduledoc "The rules for the end of work. See `docs/specs/k91-durable-tests.md`."
  use ExUnit.Case, async: true

  test "K85-AC6 AGENTS.md has the rules for the end of work" do
    guide = "AGENTS.md" |> File.read!() |> String.replace(~r/\s+/, " ")

    for rule <- [
          "The failing test comes first.",
          "Work is done only after the complete `mise run verify` is green on the exact files.",
          "A setting is ready for use only when `mise run verify` tests it.",
          "A defect that somebody finds after a ticket passed its checks gets its own ticket. " <>
            "It adds no work to the finished ticket.",
          "A red `mise run verify` still stops a release."
        ] do
      assert guide =~ rule
    end
  end
end
