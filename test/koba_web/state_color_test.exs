defmodule KobaWeb.StateColorTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Koba.Tickets.Finding
  alias KobaWeb.CoreComponents

  test "K3-AC7 each state has its own color" do
    classes =
      for state <- Finding.states() do
        html = render_component(&CoreComponents.state_badge/1, finding: %{state: state})
        [_, class] = Regex.run(~r/class="([^"]*)"/, html)
        class
      end

    assert length(Enum.uniq(classes)) == length(Finding.states())
  end

  test "#75 no state shows its name: the badge and the lists use the words of Finding.text" do
    for state <- Finding.states() do
      name = state |> to_string() |> String.replace("_", " ")
      text = Finding.text(%{state: state, waiting_for: nil})
      html = render_component(&CoreComponents.state_badge/1, finding: %{state: state})
      [_, shown] = Regex.run(~r/>\s*([^<>]*?)\s*</, html)

      assert shown == text
      refute shown == name
      refute CoreComponents.words(state) == name
    end

    assert Finding.text(:building) == "Building"
    assert Finding.text(:verifying) == "Running tests"
    assert Finding.text(:new) == "Not started"
  end

  test "K3-AC6 each wait has an icon that exists, above its text" do
    for wait <- Finding.waits() do
      html = render_component(&CoreComponents.wait_label/1, wait: wait, detail: nil)
      [_, icon] = Regex.run(~r/lucide-([a-z0-9-]+)/, html)
      assert File.exists?("deps/lucide/icons/#{icon}.svg")
      assert html =~ ~r/lucide-.*#{wait}/s
    end
  end
end
