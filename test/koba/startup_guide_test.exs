defmodule Koba.StartupGuideTest do
  use ExUnit.Case, async: true

  test "K67-AC1 the startup file reserves room for workspace instructions" do
    guide = File.read!("AGENTS.md")
    assert byte_size(guide) <= 12 * 1024

    for rule <- ["only the issues", "the yes of the owner", "K23", "mise run verify", "to `main`"] do
      assert guide =~ rule
    end
  end

  test "K67-AC2 the full generated guide stays available to contributors" do
    guide = File.read!("AGENTS.md")
    assert guide =~ "](docs/phoenix-usage.md)"
    refute guide =~ "<!-- usage-rules-start -->"
    reference = File.read!("docs/phoenix-usage.md")

    for section <-
          ~w(usage-rules phoenix:elixir phoenix:phoenix phoenix:ecto phoenix:html phoenix:liveview),
        marker <- ~w(start end) do
      assert reference =~ "<!-- #{section}-#{marker} -->"
    end
  end

  test "K67-AC3 the rules cover accessibility, outside the generated block" do
    assert File.read!("AGENTS.md") =~ "accessibility rules"

    [_generated, own] =
      "docs/phoenix-usage.md" |> File.read!() |> String.split("<!-- usage-rules-end -->")

    assert own =~ "## Accessibility"
    for word <- ["aria-label", "keyboard", "colour", ~s(role="status")], do: assert(own =~ word)
  end
end
