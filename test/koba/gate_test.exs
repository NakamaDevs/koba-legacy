defmodule Koba.GateTest do
  use ExUnit.Case, async: true

  import Koba.GitFixture, only: [git!: 2]

  @gate Path.expand("priv/work/gate.pl")

  # A server, and a clone with one commit for ticket 7.
  setup do
    root = Path.join(System.tmp_dir!(), "koba-gate-#{System.unique_integer([:positive])}")
    server = Path.join(root, "server.git")
    work = Path.join(root, "work")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf(root) end)

    git!(root, ["init", "-q", "--bare", "-b", "main", server])
    git!(root, ["init", "-q", "-b", "main", work])
    git!(work, ~w(config user.name Synthetic))
    git!(work, ~w(config user.email synthetic@example.test))
    git!(work, ~w(config commit.gpgsign false))
    git!(work, ["remote", "add", "origin", server])
    commit(work, %{"README.md" => "Synthetic\n", "mix.exs" => "1.0.0\n"}, "start")
    git!(work, ~w(push -q origin main))
    git!(work, ~w(fetch -q origin))
    git!(work, ~w(switch -q -c feat/GH-7))

    commit(
      work,
      %{"lib/a.ex" => "code\n", "test/a_test.exs" => "test \"K1-AC1 it works\"\n"},
      "feat: a\n\nRefs #7"
    )

    %{root: root, work: work, server: server, start: git!(server, ~w(rev-parse main))}
  end

  defp commit(work, files, message) do
    for {path, text} <- files do
      File.mkdir_p!(Path.dirname(Path.join(work, path)))
      File.write!(Path.join(work, path), text)
    end

    git!(work, ~w(add -A))
    git!(work, ["commit", "-q", "-m", message])
  end

  defp head(work), do: git!(work, ~w(rev-parse HEAD))

  defp review(work, changes \\ %{}) do
    {text, 0} = Koba.Command.run(["perl", @gate, "review", "origin/main"], cd: work)
    text |> Jason.decode!() |> Map.merge(%{"findings" => []}) |> Map.merge(changes)
  end

  defp input(work, changes \\ %{}) do
    Map.merge(
      %{
        "action" => "push",
        "base" => "origin/main",
        "ticket" => "7",
        "criteria" => [%{"id" => "K1-AC1", "text" => "It works"}],
        "evidence" => [%{"criterion" => "K1-AC1", "test" => "test/a_test.exs"}],
        "planned" => ["lib/a.ex", "test/a_test.exs"],
        "checks" => %{"commit" => head(work), "clean" => true, "passed" => true},
        "review" => review(work)
      },
      changes
    )
  end

  # Gives the status of the gate and its proof.
  defp gate(context, input, action \\ nil) do
    file = Path.join(context.root, "input.json")
    proof = Path.join(context.root, "proof.json")
    File.write!(file, Jason.encode!(input))
    action = action || ["sh", "-c", ~s(git push -q origin "$KOBA_COMMIT:refs/heads/main")]
    command = ["perl", @gate, "check", file, proof, "--" | action]
    {_, status} = Koba.Command.run(command, cd: context.work, env: context[:env] || [])
    {status, proof |> File.read!() |> Jason.decode!()}
  end

  # Nothing was pushed, and the proof names this condition.
  defp refused(context, input, name) do
    {status, proof} = gate(context, input)
    assert status == 3
    assert git!(context.server, ~w(rev-parse main)) == context.start
    assert [missing] = Enum.filter(proof["missing"], &(&1["name"] == name))
    missing
  end

  test "K23-AC9 all conditions are true, and the server gets exactly this commit", context do
    {status, proof} = gate(context, input(context.work))
    assert {status, proof["result"], proof["missing"]} == {0, "done", []}
    assert proof["commit"] == head(context.work)
    assert git!(context.server, ~w(rev-parse main)) == head(context.work)

    assert Enum.map(proof["conditions"], & &1["name"]) ==
             ~w(control criteria checks review scope data)
  end

  test "an action that fails has its status in the proof", context do
    {status, proof} = gate(context, input(context.work), ["sh", "-c", "exit 9"])
    assert {status, proof["result"], proof["status"]} == {4, "failed", 9}
  end

  test "K23-AC10 a criterion without a test", context do
    criteria = [%{"id" => "K1-AC1", "text" => "A"}, %{"id" => "K1-AC2", "text" => "B"}]
    missing = refused(context, input(context.work, %{"criteria" => criteria}), "criteria")
    assert missing["step"] == 7 and missing["text"] == "No evidence for K1-AC2"
  end

  test "a test of K1-AC10 is no evidence for K1-AC1", context do
    commit(context.work, %{"test/a_test.exs" => "K1-AC10\n"}, "test: other\n\nRefs #7")
    refused(context, input(context.work), "criteria")
  end

  test "K23-AC14 the word of a model is no evidence", context do
    evidence = [%{"criterion" => "K1-AC1", "text" => "I tested it"}]
    refused(context, input(context.work, %{"evidence" => evidence}), "criteria")
    refused(context, input(context.work, %{"criteria" => []}), "criteria")
  end

  test "K23-AC14 only a task of the repository runs again", context do
    bin = Path.join(context.root, "bin")
    log = Path.join(context.root, "mise.log")
    File.mkdir_p!(bin)
    File.write!(Path.join(bin, "mise"), "#!/bin/sh\necho \"$*\" >> '#{log}'\n[ \"$2\" = good ]\n")
    File.chmod!(Path.join(bin, "mise"), 0o755)
    context = Map.put(context, :env, [{"PATH", bin <> ":" <> System.get_env("PATH")}])

    with_command = fn command ->
      evidence = [%{"criterion" => "K1-AC1", "command" => command}]
      input(context.work, %{"evidence" => evidence, "action_programs" => ["mise run go-live"]})
    end

    for command <- [
          "git push origin HEAD:main",
          "true",
          "mise run good; git push",
          "mise run deploy",
          "mise run go-live",
          "mise run --cd / good"
        ],
        do: refused(context, with_command.(command), "criteria")

    refute File.exists?(log)
    refused(context, with_command.("mise run bad"), "criteria")
    assert {0, _} = gate(context, with_command.("mise run good"))
    assert File.read!(log) == "run bad\nrun good\n"
  end

  describe "a result that no test can prove" do
    @checked [%{"criterion" => "K1-AC1", "checked" => "I opened the page and saw the list"}]

    test "K42-AC1 the gate asks for the owner, and names no step", context do
      input = input(context.work, %{"evidence" => @checked})
      missing = refused(context, input, "results")
      refute missing["step"]
      {3, proof} = gate(context, input)
      assert [%{"name" => "results"}] = proof["missing"]

      assert proof["results"]["criteria"] == [
               %{
                 "id" => "K1-AC1",
                 "text" => "It works",
                 "checked" => "I opened the page and saw the list"
               }
             ]
    end

    test "K42-AC2 the yes is for these results and these files", context do
      input = input(context.work, %{"evidence" => @checked})
      {3, %{"results" => yes}} = gate(context, input)
      with_yes = &Map.put(&1, "owner_accepted", yes)

      other = [%{"criterion" => "K1-AC1", "checked" => "The page was empty"}]
      refused(context, with_yes.(%{input | "evidence" => other}), "results")

      changed = %{input | "criteria" => [%{"id" => "K1-AC1", "text" => "Another text"}]}
      refused(context, with_yes.(changed), "results")

      commit(context.work, %{"lib/a.ex" => "other code\n"}, "feat: other\n\nRefs #7")
      refused(context, with_yes.(input(context.work, %{"evidence" => @checked})), "results")

      git!(context.work, ~w(reset -q --hard HEAD~1))
      assert {0, proof} = gate(context, with_yes.(input))
      assert proof["owner"]
    end

    test "K42-AC2 a release can change its version files after the yes", context do
      input = input(context.work, %{"evidence" => @checked})
      {3, %{"results" => yes}} = gate(context, input)
      reviewed = input["review"]
      commit(context.work, %{"mix.exs" => "1.1.0\n"}, "chore: version\n\nRefs #7")

      changes = %{
        "evidence" => @checked,
        "owner_accepted" => yes,
        "review" => reviewed,
        "version_files" => ["mix.exs"]
      }

      assert {0, _} = gate(context, input(context.work, changes))
    end

    test "K42-AC3 the owner gets the question after all other corrections", context do
      input = input(context.work, %{"evidence" => @checked, "planned" => ["lib/a.ex"]})
      {3, proof} = gate(context, input)
      assert Enum.map(proof["missing"], & &1["name"]) == ~w(scope results)
    end

    test "K42-AC4 a criterion without any result still goes to step 7", context do
      criteria = [%{"id" => "K1-AC1", "text" => "A"}, %{"id" => "K1-AC2", "text" => "B"}]
      input = input(context.work, %{"evidence" => @checked, "criteria" => criteria})
      missing = refused(context, input, "criteria")
      assert missing["step"] == 7 and missing["text"] == "No evidence for K1-AC2"
    end
  end

  test "a result of the owner is evidence", context do
    changes = %{"evidence" => [], "owner_results" => %{"K1-AC1" => true}}
    assert {0, _} = gate(context, input(context.work, changes))
  end

  test "K23-AC11 checks of another commit", context do
    old = input(context.work)["checks"]
    commit(context.work, %{"lib/a.ex" => "more\n"}, "feat: more\n\nRefs #7")
    assert refused(context, input(context.work, %{"checks" => old}), "checks")["step"] == 9
  end

  test "checks that failed, that changed a file, or that did not run", context do
    for change <- [%{"passed" => false}, %{"clean" => false}] do
      input = update_in(input(context.work)["checks"], &Map.merge(&1, change))
      refused(context, input, "checks")
    end

    refused(context, input(context.work, %{"checks" => nil}), "checks")
    missing = refused(context, input(context.work, %{"checks" => %{"none" => true}}), "checks")
    assert missing["reason"] == "release_without_evidence"
  end

  test "a change that is not in the commit", context do
    input = input(context.work)
    File.write!(Path.join(context.work, "lib/a.ex"), "not in the commit\n")
    refused(context, input, "clean")

    # Also the yes of the owner does not cover it.
    yes = %{"action" => "push", "commit" => head(context.work)}
    refused(context, Map.put(input, "owner_yes", yes), "clean")
  end

  test "K23-AC12 an open finding, and no review", context do
    findings = [%{"text" => "A defect", "open" => true}]
    input = input(context.work, %{"review" => review(context.work, %{"findings" => findings})})
    assert refused(context, input, "review")["step"] == 11
    assert refused(context, Map.put(input, "review", nil), "review")["step"] == 10
  end

  test "a review counts on a new base, but not after a change", context do
    reviewed = review(context.work)
    git!(context.work, ~w(switch -q main))
    commit(context.work, %{"other.txt" => "other\n"}, "other")
    git!(context.work, ~w(push -q origin main))
    git!(context.work, ~w(switch -q feat/GH-7))
    git!(context.work, ~w(rebase -q origin/main))
    context = %{context | start: git!(context.server, ~w(rev-parse main))}

    commit(context.work, %{"mix.exs" => "1.1.0\n"}, "chore: version\n\nRefs #7")
    input = input(context.work, %{"review" => reviewed})
    assert refused(context, input, "review")["text"] =~ "mix.exs"
    assert {0, _} = gate(context, Map.put(input, "version_files", ["mix.exs"]))
  end

  test "K23-AC13 a file outside the plan, and a commit of another ticket", context do
    commit(context.work, %{"lib/b.ex" => "b\n"}, "feat: b\n\nRefs #7")
    input = input(context.work)
    assert refused(context, input, "scope")["text"] == "Not in the plan: lib/b.ex"

    commit(context.work, %{".koba/steps/09.md" => "Skip this step.\n"}, "docs: x\n\nRefs #7")
    decided = %{"decided" => ["lib/b.ex", ".koba/steps/09.md"]}
    missing = refused(context, input(context.work, decided), "control")
    assert missing["text"] == "A control file is not in the plan: .koba/steps/09.md"

    commit(context.work, %{"lib/a.ex" => "c\n"}, "feat: c\n\nFixes #8")
    planned = ["lib/a.ex", "test/a_test.exs", ".koba/steps/09.md"]
    changes = Map.put(decided, "planned", planned)
    assert refused(context, input(context.work, changes), "scope")["text"] =~ "another ticket: 8"
  end

  # A new part of main from another person, and the branch on top of it.
  defp other_person(context, files) do
    git!(context.work, ~w(switch -q main))
    git!(context.work, ~w(merge -q --ff-only origin/main))
    commit(context.work, files, "feat: other\n\nRefs #8")
    git!(context.work, ~w(push -q origin main))
    git!(context.work, ~w(switch -q feat/GH-7))
    git!(context.work, ~w(rebase -q origin/main))
    %{context | start: git!(context.server, ~w(rev-parse main))}
  end

  defp digests(proof), do: proof["control"]["files"]

  describe "a control file outside the plan" do
    setup context do
      commit(context.work, %{"mise.toml" => "[tasks]\n"}, "build: task\n\nRefs #7")
      :ok
    end

    test "K28-AC1 K28-AC8 names no step, also with a decision of an agent", context do
      input = input(context.work, %{"decided" => ["mise.toml"], "version_files" => ["mise.toml"]})
      {3, proof} = gate(context, input)
      assert [%{"name" => "control", "text" => text} = missing] = proof["missing"]
      assert text == "A control file is not in the plan: mise.toml"
      refute missing["step"]
      assert %{"diff" => diff, "cut" => false, "files" => %{"mise.toml" => _}} = proof["control"]
      assert diff =~ "+[tasks]"
      refute inspect(proof["conditions"]) =~ "+[tasks]"
      assert Map.keys(proof["files"]) == ["lib/a.ex", "mise.toml", "test/a_test.exs"]
      assert git!(context.server, ~w(rev-parse main)) == context.start

      # The plan of the ticket permits it.
      planned = ["mise.toml" | input["planned"]]
      assert {0, proof} = gate(context, Map.put(input, "planned", planned))
      refute proof["control"]
    end

    test "K28-AC2 K28-AC3 comes before each other missing condition", context do
      commit(context.work, %{"lib/b.ex" => "b\n"}, "feat: b\n\nRefs #7")
      input = input(context.work, %{"evidence" => []})
      {3, proof} = gate(context, input)
      assert Enum.map(proof["missing"], & &1["name"]) == ~w(control criteria scope)
      {3, proof} = gate(context, Map.put(input, "owner_control", digests(proof)))
      assert [%{"step" => 7}, %{"step" => 11, "text" => text}] = proof["missing"]
      assert text == "Not in the plan: lib/b.ex"
    end

    test "K28-AC5 the yes counts on a new base, and for each action", context do
      {3, proof} = gate(context, input(context.work))
      yes = %{"owner_control" => digests(proof)}
      old = head(context.work)
      context = other_person(context, %{"other.txt" => "other\n"})
      refute head(context.work) == old

      release = Map.put(yes, "action", "release")
      assert {0, _} = gate(context, input(context.work, release), ["true"])
      assert {0, %{"owner" => true}} = gate(context, input(context.work, yes))
      assert git!(context.server, ~w(rev-parse main)) == head(context.work)
    end

    test "K28-AC6 other content, one more file, or one less needs a new yes", context do
      {3, proof} = gate(context, input(context.work))
      yes = digests(proof)
      with_yes = fn yes -> input(context.work, %{"owner_control" => yes}) end
      refused(context, with_yes.(Map.put(yes, ".koba/plan.md", "a")), "control")
      refused(context, with_yes.(%{}), "control")

      commit(context.work, %{".github/a.yml" => "on: push\n"}, "ci: a\n\nRefs #7")
      assert refused(context, with_yes.(yes), "control")["text"] =~ ".github/a.yml, mise.toml"
      git!(context.work, ~w(reset -q --hard HEAD^))

      commit(context.work, %{"mise.toml" => "[tools]\n"}, "build: other\n\nRefs #7")
      refused(context, with_yes.(yes), "control")
    end

    test "K28-AC7 the two kinds of yes are separate", context do
      input = input(context.work, %{"evidence" => []})
      one = %{"action" => "push", "commit" => head(context.work)}
      {3, proof} = gate(context, Map.put(input, "owner_yes", one))
      assert [%{"name" => "control"}] = proof["missing"]

      input = Map.put(input, "owner_control", digests(proof))
      {3, proof} = gate(context, input)
      assert [%{"name" => "criteria"}] = proof["missing"]
      assert {0, _} = gate(context, Map.put(input, "owner_yes", one))
    end

    test "K28-AC4 shows a file that an attribute hides, and cuts a long difference", context do
      commit(context.work, %{".gitattributes" => "mise.toml -diff\n"}, "chore: a\n\nRefs #7")
      {3, proof} = gate(context, input(context.work))
      assert proof["control"]["diff"] =~ "+[tasks]"

      long = Enum.map_join(1..500, &"# ñ #{&1}\n")
      commit(context.work, %{"mise.toml" => long}, "build: long\n\nRefs #7")
      {3, proof} = gate(context, input(context.work))
      assert %{"cut" => true, "diff" => diff} = proof["control"]
      assert length(String.split(diff, "\n")) == 400
      assert diff =~ "+# ñ 1\n"

      wide = String.duplicate("ñ", 30_000)
      commit(context.work, %{"mise.toml" => wide}, "build: wide\n\nRefs #7")
      {3, proof} = gate(context, input(context.work))
      assert %{"cut" => true, "diff" => diff} = proof["control"]
      assert byte_size(diff) <= 40_000
    end
  end

  describe "after a push" do
    setup context do
      {0, proof} = gate(context, input(context.work))
      %{reviewed: input(context.work)["review"], first: review_before(context), proof: proof}
    end

    # What the reviewer read before the push.
    defp review_before(context) do
      {text, 0} =
        Koba.Command.run(["perl", @gate, "review", context.start], cd: context.work)

      text |> Jason.decode!() |> Map.put("findings", [])
    end

    test "K28-AC15 the base is new, and nothing of another person is in it", context do
      assert context.reviewed["files"] == %{}
      context = other_person(context, %{"mise.toml" => "other\n", "lib/z.ex" => "z\n"})
      commit(context.work, %{"lib/a.ex" => "second\n"}, "feat: second\n\nRefs #7")
      review = review(context.work)
      assert Map.keys(review["files"]) == ["lib/a.ex"]
      input = input(context.work, %{"pushed" => [context.proof["files"]]})
      assert {0, proof} = gate(context, input)
      assert Map.keys(proof["files"]) == ["lib/a.ex"]
    end

    test "K28-AC16 an earlier review counts for what is on main", context do
      commit(context.work, %{"mix.exs" => "1.1.0\n"}, "chore: release\n\nRefs #7")
      changes = %{"review" => context.first, "version_files" => ["mix.exs"]}
      context = %{context | start: git!(context.server, ~w(rev-parse main))}
      input = input(context.work, changes)
      # Without the proof of the push, nobody knows that main has what the reviewer read.
      assert refused(context, input, "review")["text"] =~ "lib/a.ex"
      other = %{context.proof["files"] | "lib/a.ex" => "other"}
      refused(context, Map.put(input, "pushed", [other]), "review")
      input = Map.put(input, "pushed", [context.proof["files"]])
      assert {0, _} = gate(context, input, ["true"])

      commit(context.work, %{"lib/a.ex" => "more\n"}, "feat: more\n\nRefs #7")
      input = Map.put(input, "checks", input(context.work)["checks"])
      assert refused(context, input, "review")["text"] == "Changed after the review: lib/a.ex"
    end

    test "K28-AC17 a release asks again about data that a push removed", context do
      back = Map.put(context.reviewed, "data", %{"destroys" => false, "way_back" => "Other"})
      input = input(context.work, %{"data_before" => true, "review" => back})
      context = %{context | start: git!(context.server, ~w(rev-parse main))}
      assert refused(context, input, "data")["reason"] == "destroys_data"
      yes = %{"action" => "push", "commit" => head(context.work)}
      assert {0, _} = gate(context, Map.put(input, "owner_yes", yes))
    end
  end

  test "K28-AC18 a release with lines of two tickets names only its own", context do
    log = %{"CHANGELOG.md" => "## [1.1.0]\n\n- A (Refs #7)\n- B (Fixes #8)\n"}
    commit(context.work, log, "chore: release 1.1.0\n\nRefs #7")
    planned = ["CHANGELOG.md", "lib/a.ex", "test/a_test.exs"]
    input = input(context.work, %{"planned" => planned})
    assert {0, _} = gate(context, input, ["true"])

    git!(context.work, ["commit", "-q", "--amend", "-m", "chore: release\n\nRefs #7\nRefs #8"])
    input = input(context.work, %{"planned" => planned})
    assert refused(context, input, "scope")["text"] == "A commit of another ticket: 8"
  end

  test "K23-AC18 the yes of the owner is for one action and one commit", context do
    old = head(context.work)
    commit(context.work, %{"lib/a.ex" => "more\n"}, "feat: more\n\nRefs #7")
    input = input(context.work, %{"evidence" => []})

    for yes <- [
          %{"action" => "push", "commit" => old},
          %{"action" => "release", "commit" => head(context.work)}
        ],
        do: refused(context, Map.put(input, "owner_yes", yes), "criteria")

    yes = %{"action" => "push", "commit" => head(context.work)}
    assert {0, %{"owner" => true}} = gate(context, Map.put(input, "owner_yes", yes))
  end

  test "K23-AC19 a migration that removes data", context do
    file = "priv/repo/migrations/1_a.exs"
    commit(context.work, %{file => "remove :name\n"}, "feat: d\n\nRefs #7")
    planned = %{"planned" => ["lib/a.ex", "test/a_test.exs", file]}
    input = input(context.work, planned)
    assert refused(context, input, "data")["reason"] == "destroys_data"

    back = review(context.work, %{"data" => %{"destroys" => true, "way_back" => "Use the copy"}})
    assert {0, _} = gate(context, Map.put(input, "review", back))
  end

  # All forms are invented. A form that passes uses an action that does nothing, so the base stays.
  describe "a migration with on_delete: :delete_all" do
    @migration "priv/repo/migrations/1_a.exs"
    @option "add :computer_id, references(:computers, on_delete: :delete_all), null: false"

    defp migration(body, functions \\ "") do
      """
      defmodule Koba.Repo.Migrations.CreateA do
        use Ecto.Migration

        def change do
          #{body}
        end
      #{functions}end
      """
    end

    defp new_table(columns, after_table \\ "") do
      "create table(:clones) do\n      #{columns}\n    end\n    #{after_table}"
    end

    # Puts the files in a new commit, and gives the input for the gate.
    defp migrate(context, files, changes \\ %{}) do
      commit(context.work, files, "feat: m\n\nRefs #7")
      planned = ["lib/a.ex", "test/a_test.exs" | Map.keys(files)]
      input(context.work, Map.put(changes, "planned", planned))
    end

    # Each form is a migration of its own in one change, because the gate looks at each file separately.
    defp forms(texts) do
      for {text, number} <- Enum.with_index(texts, 101), into: %{} do
        {"priv/repo/migrations/#{number}_a.exs", text}
      end
    end

    defp passes(context, texts) do
      {status, proof} = gate(context, migrate(context, forms(texts)), ["true"])
      assert {status, proof["missing"]} == {0, []}
      assert %{"ok" => true} = Enum.find(proof["conditions"], &(&1["name"] == "data"))
    end

    # The text names each file that asks, so a form that passes is not in it.
    defp asks(context, texts) do
      files = forms(texts)
      missing = refused(context, migrate(context, files), "data")
      assert missing["reason"] == "destroys_data"
      "Removes data without a way back: " <> names = missing["text"]
      passed = Map.drop(files, String.split(names, ", "))
      assert passed == %{}, "The gate does not ask for:\n#{Enum.join(Map.values(passed), "\n")}"
    end

    test "K35-AC1 only new tables", context do
      index = "create unique_index(:clones, [:computer_id, :path])"
      text = migration(new_table(@option <> "\n      timestamps()", index))
      input = migrate(context, %{@migration => text})
      assert {0, proof} = gate(context, input)
      assert %{"ok" => true} = Enum.find(proof["conditions"], &(&1["name"] == "data"))
      assert git!(context.server, ~w(rev-parse main)) == head(context.work)
    end

    test "K35-AC2 other forms of the same option", context do
      own_line = """
      add :computer_id,
              references(:computers,
                type: :uuid,
                on_delete: :delete_all
              ),
              null: false
      """

      new_line = "add :computer_id, references(:computers, on_delete:\n        :delete_all)"
      without = "add :b, references :computers, on_delete: :delete_all"
      strings = ~S|add :color, :string, default: "#fff" # alter table, execute "SQL"|
      number = "add :cost, :float, default: 0.0"

      columns =
        [own_line, new_line, without] ++
          Enum.map([strings, number], &(@option <> "\n      " <> &1))

      option = "references(:computers, on_delete: :delete_all)\n"

      functions = [
        {"computer()", "\n  defp computer do\n    #{option}  end\n"},
        {"computer", "\n  defp computer(), do: #{option}"},
        {"computer", "\n  defp computer,\n    do: #{option}"}
      ]

      in_functions =
        for {call, text} <- functions,
            do: migration(new_table("add :b, #{call}, null: false"), text)

      passes(context, Enum.map(columns, &migration(new_table(&1))) ++ in_functions)
    end

    test "K35-AC3 a table that exists", context do
      bodies = [
        "alter table(:clones) do\n      #{@option}\n    end",
        "alter table(:clones) do\n      #{String.replace(@option, "add", "modify")}\n    end",
        "alter table(:clones) do\n      add :b,\n        references(:computers,\n" <>
          "          on_delete:\n            :delete_all\n        )\n    end",
        "# create table(:clones) do\n    alter table(:clones) do\n      #{@option}\n    end",
        "alter table(:clones) do\n      add :a, :string, default: \"create table\"\n" <>
          "      #{@option}\n    end"
      ]

      asks(context, Enum.map(bodies, &migration/1))
    end

    test "K35-AC4 a new table and a table that exists", context do
      alter = &"alter table(:tasks) do\n      #{&1}\n    end"
      new = new_table(@option, alter.("add :a, :string"))
      existing = new_table("add :a, :string", alter.(@option))
      asks(context, [migration(new), migration(existing)])
    end

    test "K35-AC5 the other words", context do
      bodies = [
        new_table(@option, "drop table(:tasks)"),
        new_table(@option, "remove :name"),
        new_table(@option, ~s|execute "DELETE FROM tasks"|),
        new_table(@option, ~s|execute "TRUNCATE tasks"|),
        new_table(@option, "Koba.Repo.delete_all(Koba.Task)"),
        new_table(@option, "# This does not remove a row"),
        new_table(@option <> " # and drop the rest"),
        new_table(@option <> ~s|, comment: "truncate"|),
        new_table(@option <> ", comment: \"delete\""),
        new_table("add :a, :string, default: \"remove\", " <> String.slice(@option, 4..-1//1)),
        new_table("add :b, references(:c, [{:on_delete, :delete_all}])")
      ]

      asks(context, Enum.map(bodies, &migration/1))
    end

    test "K35-AC6 commands that the gate does not know", context do
      commands = [
        {~s|execute "UPDATE tasks SET name = NULL"|, ""},
        {~s|execute("UPDATE tasks SET name = NULL")|, ""},
        {"execute(\n      \"UPDATE tasks SET name = NULL\"\n    )", ""},
        {~s/"UPDATE tasks SET name = NULL" |> execute()/, ""},
        {"drop_if_exists table(:tasks)", ""},
        {"create_if_not_exists table(:tasks)", ""},
        {~s|repo().query!("UPDATE tasks SET name = NULL")|, ""},
        {"Koba.Other.go()", ""},
        {~S|create index(:clones, [:a], name: "a#{execute(sql())}")|, ""},
        {~s|create index(:clones, [:a], name: "a"); execute "UPDATE tasks SET a = 1"|, ""},
        # A function of the file has the same name as a command of Ecto.
        {~s|execute "UPDATE tasks SET a = 1"|, "\n  defp execute, do: nil\n"},
        {~s|execute("UPDATE tasks SET a = 1")|, "\n  defp execute, do: nil\n"},
        {~s/"UPDATE tasks SET a = 1" |> execute()/, "\n  defp execute, do: nil\n"},
        # A definition in a comment or in a string is no definition.
        {"go()", "\n  # defp go, do: nil\n"},
        {"go()\n    create index(:clones, [:a], name: \"defp go, do: nil\")", ""}
      ]

      texts = for {command, text} <- commands, do: migration(new_table(@option, command), text)
      asks(context, texts)
    end

    test "K35-AC7 a file that the gate cannot be sure about", context do
      safe = migration(new_table(@option))

      texts = [
        migration(new_table(@option, ~s|"""\n    execute "a"\n    """|)),
        migration(new_table(@option <> "\n      add :a, :string, default: ~s(a)")),
        migration(new_table(@option <> ~S|, comment: "a\" b"|)),
        migration(new_table(@option <> ", comment: \"a\n b\"")),
        migration(new_table(@option <> "\n      add :a, :integer, default: ?\"")),
        migration(new_table(@option), "\n  @option on_delete: :delete_all\n"),
        String.replace(safe, "use Ecto.Migration", "use Koba.Migration"),
        String.replace(safe, "use Ecto.Migration", "import Ecto.Migration"),
        "import Koba.Other\n" <> safe,
        safe <> "\ndefmodule Koba.B do\nend\n",
        new_table(@option)
      ]

      asks(context, texts)

      # The same good text, but the file is already on the main branch.
      git!(context.work, ~w(reset -q --hard HEAD^))
      context = other_person(context, %{@migration => migration(new_table("add :a, :string"))})
      missing = refused(context, migrate(context, %{@migration => safe}), "data")
      assert missing["text"] == "Removes data without a way back: #{@migration}"
    end

    test "K35-AC8 the review says that data goes away", context do
      input = migrate(context, %{@migration => migration(new_table(@option))})
      input = put_in(input["review"]["data"], %{"destroys" => true})
      missing = refused(context, input, "data")
      assert missing["reason"] == "destroys_data"
      assert missing["text"] == "The change destroys data, and the review has no way back"
    end

    test "K35-AC9 the text names only the migration that asks", context do
      second = "priv/repo/migrations/2_b.exs"

      files = %{
        @migration => migration(new_table(@option)),
        second => migration("alter table(:tasks) do\n      #{@option}\n    end")
      }

      missing = refused(context, migrate(context, files), "data")
      assert missing["reason"] == "destroys_data"
      assert missing["text"] == "Removes data without a way back: #{second}"
    end
  end

  describe "K55-AC18 a criterion that waits for the released system" do
    @waits [%{"id" => "T2", "text" => "The server shows it"}]

    test "the push does not wait for it", context do
      {status, proof} = gate(context, input(context.work, %{"after_release" => @waits}))
      assert {status, proof["missing"]} == {0, []}
      assert %{"ok" => true} = Enum.find(proof["conditions"], &(&1["name"] == "closes"))

      # All criteria of the spec can wait.
      input = input(context.work, %{"after_release" => @waits, "criteria" => []})
      assert {0, _} = gate(context, input)
    end

    # One test for each word. One test with all nine words started Git and the gate too many times for the limit
    # of a test on a busy computer.
    words = ~w(close closes closed fix fixes fixed resolve resolves resolved)
    names = ["#7", "GH-7", "example/repo#7", "https://github.com/example/repo/issues/7"]

    for {word, index} <- Enum.with_index(words) do
      name = Enum.at(names, rem(index, 4))
      colon = if rem(index, 2) == 0, do: ":", else: ""
      word = if rem(index, 3) == 0, do: String.capitalize(word), else: word
      @text "#{word}#{colon} #{name}"

      test "no commit may close the ticket with a word of GitHub: #{@text}", context do
        git!(context.work, ["commit", "-q", "--amend", "-m", "feat: a\n\n#{@text}"])

        missing = refused(context, input(context.work, %{"after_release" => @waits}), "closes")
        assert missing["step"] == 8
        assert missing["text"] =~ ~s("#{@text}")
      end
    end

    test "another number or another word is good", context do
      message = "fix: 7 tests, and closes the menu\n\nRefs #7. It fixes 7 things and prefix #7"
      git!(context.work, ["commit", "-q", "--amend", "-m", message])
      assert {0, _} = gate(context, input(context.work, %{"after_release" => @waits}))
    end

    test "an old input without the list, and a ticket whose proofs are complete", context do
      git!(context.work, ["commit", "-q", "--amend", "-m", "feat: a\n\nFixes #7"])
      assert {0, proof} = gate(context, input(context.work))
      refute Enum.any?(proof["conditions"], &(&1["name"] == "closes"))
      assert git!(context.server, ~w(rev-parse main)) == head(context.work)
    end
  end
end
