defmodule Koba.StoriesTest do
  use ExUnit.Case, async: true

  alias Koba.Stories

  @story """
  ```story
  Story: J01 Leave work overnight
    When I leave a long test running,
    I want to see the last confirmed result,
    so I can decide whether to intervene.
    Checks: K82-AC1, K82-AC3
  ```
  """
  @person """
  ```story
  Story: US-17 Inspect a delivery
    As a release owner,
    I want to check the running version,
    so that my status report reflects what people can use.
    Checks: K82-AC3
  ```
  """
  @scenarios """
  ```gherkin
  Scenario: K82-AC1 A new test
    Given a test
  Scenario Outline: K82-AC3 A result
    Then the owner can act
  ```
  """

  defp errors(files) do
    assert {:error, errors} = Stories.check(files)

    assert Enum.all?(errors, fn error ->
             is_binary(error.path) and is_integer(error.line) and error.line > 0 and
               is_binary(error.rule) and is_binary(error.message) and error.message != ""
           end)

    errors
  end

  test "K83-AC1 resolve both templates across files in either order" do
    files = [{"stories.md", @story <> @person}, {"checks.md", @scenarios}]
    assert {:ok, ^files} = Stories.check(files)
    reverse = Enum.reverse(files)
    assert {:ok, ^reverse} = Stories.check(reverse)
  end

  test "K83-AC1 starters and optional commas keep the writer's words" do
    story =
      @person
      |> String.replace("As a release owner,", "as an operator")
      |> String.replace(
        "I want to check the running version,",
        "i WANT to check the running version"
      )
      |> String.replace("so that", "So that")

    assert {:ok, [{"a.md", ^story}, _]} = Stories.check([{"a.md", story}, {"b.md", @scenarios}])

    job =
      String.replace(
        @story,
        "When I leave a long test running,",
        "WHEN I leave a long test running"
      )

    assert {:ok, [{"a.md", ^job}, _]} = Stories.check([{"a.md", job}, {"b.md", @scenarios}])
  end

  test "K83-AC1 a noun goal and a complete reason are valid" do
    story =
      String.replace(
        @story,
        "I want to see the last confirmed result,",
        "I want a readable report"
      )

    assert {:ok, [{"a.md", ^story}, _]} = Stories.check([{"a.md", story}, {"b.md", @scenarios}])

    for reason <- ["so I can.", "so that.", "so I can", "so that", "so."] do
      bad = String.replace(@story, "so I can decide whether to intervene.", reason)
      assert [%{rule: "benefit", line: 5}] = errors([{"a.md", bad}, {"b.md", @scenarios}])
    end
  end

  test "K83-AC2 incompatible scenario names must not share one reference" do
    changed = String.replace(@scenarios, "A new test", "A different check")
    input = [{"a.md", @story <> @scenarios}, {"b.md", changed}]
    assert [%{rule: "duplicate-scenario", path: "b.md", line: 2}] = errors(input)
    same = [{"a.md", @story <> @scenarios}, {"b.md", @scenarios}]
    assert {:ok, ^same} = Stories.check(same)
  end

  test "K83-AC2 report duplicate IDs and missing and repeated checks in input order" do
    bad = String.replace(@story, "K82-AC1, K82-AC3", "K82-AC1, K82-AC1, K82-AC9")
    found = errors([{"z.md", bad}, {"a.md", @story}, {"checks.md", @scenarios}])

    assert Enum.map(found, &{&1.path, &1.line, &1.rule}) == [
             {"z.md", 6, "duplicate-reference"},
             {"z.md", 6, "missing-reference"},
             {"a.md", 2, "duplicate-id"}
           ]

    assert Enum.at(found, 1).message =~ "K82-AC9"
  end

  test "K83-AC2 catch an invalid title, fields, and separators without guessing" do
    for {from, to, line, rule} <- [
          {"J01 Leave work overnight", "J01", 2, "title"},
          {"J01 Leave work overnight", "J01 TODO", 2, "placeholder"},
          {"J01 Leave work overnight", "J01 TBD.", 2, "placeholder"},
          {"J01 Leave work overnight", "J01 ...", 2, "placeholder"},
          {"J01", "??", 2, "story-id"},
          {"Story:", "Name:", 2, "title"},
          {"When I leave a long test running,", "As an,", 3, "when"},
          {"I want to see the last confirmed result,", "I want to", 4, "want"},
          {"I want to see the last confirmed result,", "I want to <goal>,", 4, "placeholder"},
          {"so I can decide whether to intervene.", "so that", 5, "benefit"},
          {"Checks: K82-AC1, K82-AC3", "Checks:", 6, "checks"},
          {"K82-AC1, K82-AC3", "K82-AC1,", 6, "checks"},
          {"K82-AC1, K82-AC3", "K82-AC1 K82-AC3", 6, "checks"},
          {"K82-AC1, K82-AC3", "K82-AC1, , K82-AC3", 6, "checks"}
        ] do
      bad = String.replace(@story, from, to)
      assert [%{line: ^line, rule: ^rule}] = errors([{"a.md", bad}, {"b.md", @scenarios}])
    end
  end

  test "K83-AC3 preserve the surrounding text, inline spaces, and every newline" do
    body =
      "```story  \r\n  Story :  J01  Read `a  b` \n\tWhen   I see `a  b` ,\r\n I  want to read it, \n so  that it works. \n Checks : K82-AC1 ,K82-AC3  \r\n```"

    expected =
      "```story  \r\nStory: J01 Read `a  b`\n  When I see `a  b`,\r\n  I want to read it,\n  so that it works.\n  Checks: K82-AC1, K82-AC3\r\n```"

    other = "A title  \r\n\r\n```elixir\n  :ok  \n```\n" <> @scenarios
    files = [{"a.md", other <> body}, {"plain.md", "Text.  \r\n"}]
    assert {:ok, formatted} = Stories.check(files)
    assert formatted == [{"a.md", other <> expected}, {"plain.md", "Text.  \r\n"}]
    assert {:ok, ^formatted} = Stories.check(formatted)
  end

  test "K83-AC3 ignore examples in outer fences of either kind and keep their exact bytes" do
    masked = "````markdown\n" <> @story <> @scenarios <> "```\n````\n"
    other = "~~~~~text\n" <> @story <> "~~~~\n~~~~~\n"
    actual = String.replace(@story, "```", "~~~")
    input = masked <> other <> actual <> @scenarios
    assert {:ok, [{"a.md", ^input}]} = Stories.check([{"a.md", input}])
    assert [%{rule: "no-stories"}] = errors([{"a.md", masked <> other}])
    missing = errors([{"a.md", masked <> actual}])
    assert Enum.map(missing, & &1.rule) == ~w(missing-reference missing-reference)
  end

  test "K83-AC3 use only the closing fence of the same type and sufficient length" do
    story = String.replace(@story, "```", "````")
    broken = String.replace(story, "````\n", "~~~\n```\n")
    assert [%{line: 1, rule: "fence"}] = errors([{"a.md", broken}])
    source = "    ```story\n  Example only\n    ```\n" <> story <> @scenarios
    assert {:ok, [{"a.md", ^source}]} = Stories.check([{"a.md", source}])
  end

  test "K83-AC4 a bad batch returns only errors, including malformed input" do
    short = String.replace(@story, "  I want to see the last confirmed result,\n", "")
    assert [%{rule: "shape"}] = errors([{"good.md", @person <> @scenarios}, {"short.md", short}])
    assert [%{rule: "input"}] = errors([{"bad.md", <<255>>}])
    assert [%{rule: "input"}] = errors([{"bad.md", nil}])
    assert [%{rule: "input"}] = errors([:bad])
    assert [%{rule: "input"}] = errors(nil)
    assert [%{rule: "no-stories"}] = errors([])
    assert [%{rule: "no-stories", path: "checks.md"}] = errors([{"checks.md", @scenarios}])
  end

  test "K83-AC4 malformed groups and an unclosed scenario cannot authorize a reference" do
    assert [%{rule: "input"}] = errors([{"a.md", @story} | :bad])
    assert [%{rule: "input"}] = errors([{<<255>>, @story}])
    assert [%{rule: "input"}] = errors([{"a.md", <<0>>}])
    assert [%{rule: "input"}] = errors([{"", @story}])
    incomplete = String.trim_trailing(@scenarios, "```\n")

    assert [%{rule: "missing-reference"}] =
             errors([{"story.md", @person}, {"tests.md", incomplete}])
  end

  test "K83-AC3 keep a BOM, Unicode and text that looks like a fence" do
    source =
      "\uFEFF" <> String.replace(@story, "Leave work overnight", "Read a résumé") <> @scenarios

    assert {:ok, [{"a.md", ^source}]} = Stories.check([{"a.md", source}])
    example = "Text ```story\r\n  ```elixir\r\n```story\r\n  ```\r\n"

    assert {:ok, [{"a.md", ^example}, _]} =
             Stories.check([{"a.md", example}, {"b.md", @story <> @scenarios}])
  end

  test "K83-AC3 HTML comments cannot supply a story or a scenario" do
    masked =
      "Text <!-- another example\r\n" <>
        String.replace(@story, "  When", " When") <>
        @scenarios <> "--> More text\n"

    assert [%{rule: "no-stories"}] = errors([{"hidden.md", masked}])
    assert [%{rule: "missing-reference"}] = errors([{"hidden.md", masked}, {"story.md", @person}])
    input = masked <> "<!-- inline -->\n" <> @story <> @scenarios
    assert {:ok, [{"a.md", ^input}]} = Stories.check([{"a.md", input}])
    hidden = "<!--\n" <> @story <> @scenarios
    assert [%{rule: "no-stories"}] = errors([{"hidden.md", hidden}])
    commented = "```gherkin\n<!--\nScenario: K82-AC3 A commented example\n-->\n```\n"

    assert [%{rule: "missing-reference"}] =
             errors([{"story.md", @person}, {"tests.md", commented}])
  end

  test "K83-AC3 literal comment markers do not hide the following story" do
    example = "See `<!--` and `-->` in the manual.\n```html\n<!--\n```\n"
    story = String.replace(@story, "I leave a long test running", "I type `<!--`")
    source = example <> story <> @scenarios
    assert {:ok, [{"a.md", ^source}]} = Stories.check([{"a.md", source}])
    inline = "Before <!-- one --> after <!-- two\n" <> @story <> "-->\n" <> @scenarios
    assert [%{rule: "no-stories"}] = errors([{"a.md", inline}])
  end

  test "K83-AC2 Gherkin doc strings and empty titles cannot resolve a reference" do
    for opening <- ["\"\"\"", "\"\"\"application/json", "\"\"\" text/plain"] do
      examples =
        "```gherkin\nScenario: K82-AC1 A real test\n  Given this example\n    " <>
          opening <> "\nScenario: K82-AC3 A fake test\n    \"\"\"\n```\n"

      assert [%{rule: "missing-reference", line: 6}] = errors([{"a.md", @person <> examples}])
      valid = examples <> "```gherkin\nScenario Outline: K82-AC3 A real result\n```\n"
      source = @person <> valid
      assert {:ok, [{"a.md", ^source}]} = Stories.check([{"a.md", source}])
    end

    for title <- ["", " ", ".", ":", "\u200B"] do
      examples = "```gherkin\nScenario: K82-AC3" <> title <> "\n```\n"
      assert [%{rule: "missing-reference", line: 6}] = errors([{"a.md", @person <> examples}])
    end
  end

  test "K83-AC2 reject invisible statements and wrapped placeholders without changing literal words" do
    for {from, to} <- [
          {"so I can decide whether to intervene.", "so I can TODO."},
          {"so I can decide whether to intervene.", "so that I can (TBD)."},
          {"When I leave a long test running,", "When \u200B"},
          {"When I leave a long test running,", "When \u200D\uFEFF,"},
          {"I want to see the last confirmed result,", "I want to [TODO],"},
          {"I want to see the last confirmed result,", "I want to `TODO`."},
          {"I want to see the last confirmed result,", "I want to {{goal}},"}
        ] do
      assert [_] = errors([{"a.md", String.replace(@story, from, to)}, {"b.md", @scenarios}])
    end

    story = String.replace(@story, "I leave a long test running", "I see a TODO item")
    assert {:ok, [{"a.md", ^story}, _]} = Stories.check([{"a.md", story}, {"b.md", @scenarios}])
  end

  test "K83-AC2 backtick doc strings inside a tilde fence cannot define a scenario" do
    example =
      "~~~gherkin\n  Given text\n    ```text/plain\nScenario: K82-AC3 Fake\n    ```\n~~~\n"

    assert [%{rule: "missing-reference"}] = errors([{"story.md", @person <> example}])

    real = String.replace(example, "~~~\n", "Scenario: K82-AC3 Real\n~~~\n")
    assert {:ok, _} = Stories.check([{"story.md", @person <> real}])
  end

  test "K83-AC3 the project stories are valid and formatted together" do
    files = Path.wildcard("docs/design/*.md") |> Enum.map(&{&1, File.read!(&1)})
    assert {:ok, ^files} = Stories.check(files)
  end

  test "K83-AC2 invisible controls, hidden placeholders and repeated separators are invalid" do
    for field <- [
          "When \u0001",
          "When \u001B",
          "When TODO\u200B,",
          "When I leave ,  ,",
          "When I leave,,"
        ] do
      source = String.replace(@story, "When I leave a long test running,", field)
      assert [%{line: 3}] = errors([{"a.md", source}, {"b.md", @scenarios}])
    end

    source = String.replace(@story, "When I leave a long test running,", "When I leave\u200B,")
    assert {:ok, [{"a.md", ^source}, _]} = Stories.check([{"a.md", source}, {"b.md", @scenarios}])
  end

  test "K83-AC5 a format check can compare the original and corrected lines" do
    original = String.replace(@story, "  When", " When")
    files = [{"a.md", original}, {"checks.md", @scenarios}]
    assert {:ok, [{"a.md", @story}, {"checks.md", @scenarios}]} = Stories.check(files)
    assert hd(files) == {"a.md", original}
  end

  test "K83-AC3 a backtick in a comment does not hide the later stories" do
    source = "<!-- `x -->`\n" <> @story
    assert {:ok, _} = Stories.check([{"a.md", source}, {"b.md", @scenarios}])
  end

  test "K83-AC3 a comment after code on one line hides its content" do
    source = "```x``` <!--\n" <> @story <> "\n-->\n"
    assert [%{rule: "no-stories"}] = errors([{"a.md", source}, {"b.md", @scenarios}])
  end
end
