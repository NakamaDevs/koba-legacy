defmodule Koba.SpecsCheckTest do
  @moduledoc """
  `scripts/specs.pl`, the program of `mise run checks:specs` (#40). Each test has its own folder with specs,
  result files of a run of the tests, and the two lists. No test here starts the tests of Koba.
  """
  use ExUnit.Case, async: true

  @script Path.expand("scripts/specs.pl")

  setup context do
    %{tmp_dir: root} = Koba.FolderFixture.folder(context)
    File.mkdir_p!(Path.join(root, "docs/specs"))
    File.mkdir_p!(Path.join(root, "results"))
    %{root: root}
  end

  defp spec!(root, ids) do
    lines = Enum.map_join(ids, "\n", &"Scenario: #{&1} Something works\n  Then it works\n")
    File.write!(Path.join(root, "docs/specs/k1-first.md"), "# K1\n\n```gherkin\n#{lines}```\n")
  end

  defp results!(root, tests, run \\ %{}) do
    lines =
      for {name, state} <- tests do
        Jason.encode!(%{
          file: "test/first_test.exs",
          module: "FirstTest",
          name: "test " <> name,
          state: state,
          microseconds: 1_000
        })
      end

    File.write!(Path.join(root, "results/part-1.jsonl"), Enum.join(lines, "\n") <> "\n")

    run =
      Map.merge(
        %{complete: true, stopped: false, content: "", parts: 1, status: %{"1" => 0}},
        run
      )

    File.write!(Path.join(root, "results/run.json"), Jason.encode!(run))
  end

  defp remote!(root) do
    remote = root <> "-remote"
    File.mkdir_p!(remote)
    Koba.GitFixture.git!(remote, ~w(init -q --bare))
    remote
  end

  defp check(root, more \\ ["--other-content"]) do
    arguments =
      [@script, "--specs", "docs/specs", "--results", "results", "--gaps", "gaps.txt"] ++
        ["--people", "people.txt"] ++ more

    System.cmd("perl", arguments, cd: root, stderr_to_stdout: true)
  end

  test "each criterion with a test that passed has proof, and the first line is the sentence", %{
    root: root
  } do
    spec!(root, ~w(K1-AC1 K1-AC2 K1-AC10))

    results!(root, [
      {"K1-AC1 the first one", "passed"},
      {"K1-AC2 K1-AC10 two of them", "passed"},
      {"no criterion", "passed"}
    ])

    assert {output, 0} = check(root)
    assert hd(String.split(output, "\n")) == "3 of 3 criteria have proof."
    assert output =~ "The run had 3 tests: 3 passed."
    assert output =~ "They do not prove that the software has no faults."

    report = root |> Path.join("results/specs.json") |> File.read!() |> Jason.decode!()
    assert %{"proven" => 3, "criteria" => 3, "errors" => []} = report

    assert [%{"id" => "K1-AC1", "result" => "test", "tests" => [%{"state" => "passed"}]} | _] =
             report["list"]
  end

  test "a page reads the file of the command: the sentence and what is not proven", %{root: root} do
    alias Koba.Specs.Proof

    assert Proof.read([Path.join(root, "none"), root]) == %{state: :none}
    spec!(root, ~w(K1-AC1 K1-AC2 K1-AC3))
    assert Proof.read([root]) == %{state: :unchecked}

    File.write!(Path.join(root, "gaps.txt"), "K1-AC2 nobody wrote the test\n")
    results!(root, [{"K1-AC1 the first one", "passed"}])
    assert {output, 1} = check(root)
    assert output =~ Proof.note()

    proof = Proof.file(Path.join(root, "results/specs.json"))
    assert %{state: :checked, proven: 1, criteria: 3, current?: true} = proof

    assert [
             %{id: "K1-AC2", reason: "An old gap: nobody wrote the test"},
             %{id: "K1-AC3", reason: "No test that passed proves it"}
           ] = proof.open

    # The page looks in the folder where `mise run checks:specs` writes.
    File.mkdir_p!(Path.join(root, "tmp/test-results"))

    File.cp!(
      Path.join(root, "results/specs.json"),
      Path.join(root, "tmp/test-results/specs.json")
    )

    # The copy has its own time.
    assert Map.delete(Proof.read([root]), :at) == Map.delete(proof, :at)
  end

  test "the identifier is a complete word: K1-AC1 is not in K1-AC10", %{root: root} do
    spec!(root, ~w(K1-AC1 K1-AC10))
    results!(root, [{"K1-AC10 the tenth one", "passed"}])

    assert {output, 1} = check(root)
    assert output =~ "1 of 2 criteria have proof."
    assert output =~ "K1-AC1 has no proof (docs/specs/k1-first.md)"
  end

  test "a test that was skipped, excluded or not valid is not proof", %{root: root} do
    spec!(root, ~w(K1-AC1 K1-AC2 K1-AC3))

    results!(root, [
      {"K1-AC1 one", "skipped"},
      {"K1-AC2 two", "excluded"},
      {"K1-AC3 three", "invalid"}
    ])

    assert {output, 1} = check(root)
    assert output =~ "0 of 3 criteria have proof."
    assert output =~ "K1-AC1 has no proof"
    assert output =~ "A test that did not run is not proof: skipped: test/first_test.exs"
    assert output =~ "K1-AC2 has no proof"
    assert output =~ "K1-AC3 failed"
  end

  test "a failed test is not proof, also when another test of the criterion passed", %{root: root} do
    spec!(root, ~w(K1-AC1))
    results!(root, [{"K1-AC1 one", "passed"}, {"K1-AC1 another", "failed"}])

    assert {output, 1} = check(root)
    assert output =~ "0 of 1 criteria have proof."
    assert output =~ "K1-AC1 failed: test/first_test.exs: test K1-AC1 another"
  end

  test "an old gap is not proven and does not stop the check, and a new criterion does", %{
    root: root
  } do
    spec!(root, ~w(K1-AC1 K1-AC2 K1-AC3))
    results!(root, [{"K1-AC1 one", "passed"}])
    File.write!(Path.join(root, "gaps.txt"), "# Old gaps\nK1-AC2 only a real server shows it\n")

    assert {output, 1} = check(root)
    assert output =~ "1 of 3 criteria have proof."

    assert output =~
             "Not proven, old gaps:\n  K1-AC2 (docs/specs/k1-first.md): only a real server"

    assert output =~ "K1-AC3 has no proof"
    refute output =~ "K1-AC2 has no proof"

    File.write!(Path.join(root, "gaps.txt"), "K1-AC2 a\nK1-AC3 b\n")
    assert {output, 0} = check(root)
    assert output =~ "1 of 3 criteria have proof."
  end

  test "a gap that has proof now, and a gap that is no criterion, must go out of the list", %{
    root: root
  } do
    spec!(root, ~w(K1-AC1))
    results!(root, [{"K1-AC1 one", "passed"}])
    File.write!(Path.join(root, "gaps.txt"), "K1-AC1 old\nK9-AC9 gone\n")

    assert {output, 1} = check(root)
    assert output =~ "gaps.txt: K1-AC1 has proof now. Remove its line"
    assert output =~ "gaps.txt: K9-AC9 is not a criterion of docs/specs"
  end

  test "the list of old gaps can only get shorter", %{root: root} do
    import Koba.GitFixture
    spec!(root, ~w(K1-AC1 K1-AC2))
    results!(root, [{"no criterion", "passed"}])
    File.write!(Path.join(root, "gaps.txt"), "K1-AC1 old\n")
    repository!(root, remote!(root))
    File.write!(Path.join(root, ".gitignore"), "results/\n")
    git!(root, ~w(add -A))
    commit!(root, "The first list")
    git!(root, ~w(push --quiet origin HEAD:main))

    File.write!(Path.join(root, "gaps.txt"), "K1-AC1 old\nK1-AC2 new\n")
    assert {output, 1} = check(root)
    assert output =~ "gaps.txt: K1-AC2 is a new line. The list of old gaps can only get shorter"

    File.write!(Path.join(root, "gaps.txt"), "K1-AC1 old\n")
    assert {output, 1} = check(root)
    refute output =~ "is a new line"
    assert output =~ "K1-AC2 has no proof"
  end

  test "the result of a person is proof when it has the date, the name, and what the person saw",
       %{root: root} do
    spec!(root, ~w(K1-AC1 K1-AC2))
    results!(root, [{"no criterion", "passed"}])

    File.write!(
      Path.join(root, "people.txt"),
      "K1-AC1 | 2026-12-29 | owner | The page opened on the phone\nK1-AC2 | owner\n"
    )

    assert {output, 1} = check(root)
    assert output =~ "1 of 2 criteria have proof."

    assert output =~
             "Proven by a person:\n  K1-AC1 (docs/specs/k1-first.md): 2026-12-29, owner: The page"

    assert output =~
             "people.txt: a line needs a criterion, a date, a name, and what the person saw"

    assert output =~ "K1-AC2 has no proof"
  end

  test "a repository without specs says no specs, and never that something is proven", %{
    root: root
  } do
    results!(root, [{"K1-AC1 one", "passed"}])
    assert {output, 0} = check(root)
    assert output =~ ~r/\Ano specs: /
    refute output =~ "have proof"
    refute output =~ "certified"
  end

  test "no results, results of some files, a stopped run, and a red part give no proof", %{
    root: root
  } do
    spec!(root, ~w(K1-AC1))
    assert {output, 1} = check(root)
    assert output =~ "1 criteria, and none has proof from this run."
    assert output =~ "No complete run of the tests"

    results!(root, [{"K1-AC1 one", "passed"}], %{complete: false})
    assert {output, 1} = check(root)
    assert output =~ "had only some files"

    results!(root, [{"K1-AC1 one", "passed"}], %{stopped: true})
    assert {output, 1} = check(root)
    assert output =~ "was stopped"

    results!(root, [{"K1-AC1 one", "passed"}], %{status: %{"1" => 2}})
    assert {output, 1} = check(root)
    assert output =~ "Part 1 of the tests did not pass"
  end

  test "results for other files are not proof", %{root: root} do
    import Koba.GitFixture
    spec!(root, ~w(K1-AC1))
    repository!(root, remote!(root))
    File.write!(Path.join(root, ".gitignore"), "results/\n")
    git!(root, ~w(add -A))
    commit!(root, "The spec")
    head = String.trim(git!(root, ~w(rev-parse HEAD)))

    results!(root, [{"K1-AC1 one", "passed"}], %{content: head})
    assert {output, 0} = check(root, [])
    assert output =~ "1 of 1 criteria have proof."

    File.write!(Path.join(root, "docs/specs/k1-first.md"), "changed\nScenario: K1-AC1 x\n")
    assert {output, 1} = check(root, [])
    assert output =~ "The files changed after the last run of the tests"

    results!(root, [{"K1-AC1 one", "passed"}], %{content: ""})
    assert {output, 1} = check(root, [])
    assert output =~ "The files changed after the last run of the tests"
  end

  test "the formatter writes passed only for a test that ran and passed" do
    test = %ExUnit.Test{name: :"test K1-AC1 one", module: Koba.SpecsCheckTest, time: 12}
    test = %{test | tags: %{file: Path.expand("test/koba/specs_check_test.exs")}}

    assert Koba.TestResults.line(test) == %{
             "file" => "test/koba/specs_check_test.exs",
             "module" => "Koba.SpecsCheckTest",
             "name" => "test K1-AC1 one",
             "state" => "passed",
             "microseconds" => 12
           }

    for {state, text} <- [
          {{:failed, []}, "failed"},
          {{:skipped, "x"}, "skipped"},
          {{:excluded, "x"}, "excluded"},
          {{:invalid, %ExUnit.TestModule{}}, "invalid"}
        ],
        do: assert(Koba.TestResults.line(%{test | state: state})["state"] == text)
  end

  test "the task checks:specs runs after the tests in the checks of the repository" do
    tasks = File.read!("mise.toml")
    assert tasks =~ ~s([tasks."checks:specs"]\n)
    assert tasks =~ ~s(run = "perl scripts/specs.pl"\n)
    assert tasks =~ ~s(  "mise run checks:test",\n  "mise run checks:specs",\n])
  end
end
