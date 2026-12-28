defmodule Koba.ImageWorkflowTest do
  @moduledoc """
  The workflow that publishes the images, from `docs/specs/k37-run-on-a-server.md`. These tests publish
  nothing and use no network: `docker`, `curl`, `gh`, and `git` are false programs here. All tokens, commits,
  and digests are invented.
  """
  use ExUnit.Case, async: true

  setup {Koba.FolderFixture, :folder}

  @file_name ".github/workflows/image.yml"
  @commit String.duplicate("c", 40)
  @koba "sha256:" <> String.duplicate("a", 64)
  @db "sha256:" <> String.duplicate("b", 64)
  @token "invented-github-token"

  defp workflow, do: YamlElixir.read_from_file!(@file_name)
  defp jobs, do: workflow()["jobs"]
  defp steps, do: for({_name, job} <- jobs(), step <- job["steps"], do: step)

  test "K37-AC20 only a person starts it, with one tag, and one run at a time" do
    assert %{"workflow_dispatch" => %{"inputs" => inputs}} = on = workflow()["on"]
    assert map_size(on) == 1
    assert Map.keys(inputs) == ["tag"]
    assert %{"required" => true, "type" => "string"} = inputs["tag"]
    assert %{"cancel-in-progress" => false, "group" => "image"} = workflow()["concurrency"]
  end

  test "K37-AC20 it uses only a runner of GitHub, and each job has only its own rights" do
    assert workflow()["permissions"] == %{}

    assert Map.new(jobs(), fn {name, job} -> {name, job["permissions"]} end) == %{
             "check" => %{"contents" => "read"},
             "build" => %{"contents" => "read"},
             "publish" => %{
               "contents" => "read",
               "packages" => "write",
               "id-token" => "write",
               "attestations" => "write"
             }
           }

    for {name, job} <- jobs() do
      assert job["runs-on"] == "ubuntu-24.04-arm", name
      assert is_integer(job["timeout-minutes"]), name
    end

    # The job that can write builds nothing, and has only the workflow of main and the tested images.
    assert jobs()["publish"]["needs"] == ["check", "build"]
    publish = inspect(jobs()["publish"]["steps"], limit: :infinity)
    refute publish =~ "image.sh build"
    refute publish =~ "source"
  end

  test "K37-AC20 each action has a full commit, and no input goes into a shell line" do
    lines = for [line] <- Regex.scan(~r/^.*\buses:.*$/m, File.read!(@file_name)), do: line
    assert length(lines) == 8

    for line <- lines,
        do: assert(line =~ ~r/uses: actions\/[a-z-]+@[0-9a-f]{40} # v\d+\.\d+\.\d+\z/, line)

    for step <- steps() do
      refute (step["run"] || "") =~ "${{"
      refute (step["run"] || "") =~ ~r/\$\{?TAG/

      if (step["uses"] || "") =~ "checkout",
        do: assert(step["with"]["persist-credentials"] == false)
    end

    # Only the built-in token, and only in the steps that need it.
    refute File.read!(@file_name) =~ "secrets."
    with_token = for step <- steps(), step["env"]["GH_TOKEN"], do: step["run"]
    assert Enum.sort(with_token) == for(name <- ~w(check publish verify), do: run(name))
  end

  defp run(name), do: "sh scripts/server/image.sh #{name}"

  # Each false program writes its call to a file. The registry has the tags of the file `tags`, and a push
  # adds one.
  defp image(root, part, options \\ []) do
    env = Map.new(options[:env] || %{})

    programs = %{
      "gh" => """
      [ "$1" = attestation ] || echo "$RELEASE"
      exit "${GH_STATUS:-0}"
      """,
      "git" => """
      case "$1" in rev-parse) echo #{@commit} ;; merge-base) exit "${ON_MAIN:-0}" ;; esac
      """,
      "docker" => """
      case "$1 $2" in
        "login "*) cat > "$ROOT/password" ;;
        "push "*) name=${2##*/}; echo "${name%:*}" >> "$ROOT/tags" ;;
        "image inspect") echo "ghcr.io/nakamadevs/koba@${PUSHED:-#{@koba}}"; echo "ghcr.io/nakamadevs/koba-db@#{@db}" ;;
      esac
      """,
      "curl" => """
      cat >> "$ROOT/input"
      case "$*" in
        */token*) echo '{"token": "invented.registry-token"}'; exit ;;
        */koba/*) name=koba digest=#{@koba} ;;
        *) name=koba-db digest=#{@db} ;;
      esac
      if [ -n "$ANSWER" ]; then printf "$ANSWER"
      elif grep -qx $name "$ROOT/tags"; then printf 'HTTP/2 200 \\r\\nDocker-Content-Digest: %s\\r\\n\\r\\n' $digest
      else printf 'HTTP/2 404 \\r\\n\\r\\n'; fi
      """
    }

    for {name, text} <- programs do
      path = Path.join(root, name)
      File.write!(path, ~s(#!/bin/sh\necho "#{name} $*" >> "$ROOT/calls"\n) <> text)
      File.chmod!(path, 0o755)
    end

    for name <- ~w(calls tags output summary input), do: File.write!(Path.join(root, name), "")
    File.write!(Path.join(root, "tags"), options[:tags] || "")

    {text, status} =
      System.cmd("sh", ["scripts/server/image.sh", part],
        env:
          Map.merge(
            %{
              "ROOT" => root,
              "PATH" => root <> ":" <> System.get_env("PATH"),
              "TAG" => "v0.28.0",
              "COMMIT" => @commit,
              "KOBA" => @koba,
              "KOBA_DB" => @db,
              "RELEASE" => "v0.28.0 false false",
              "ANSWER" => "",
              "GH_TOKEN" => @token,
              "GITHUB_ACTOR" => "invented-person",
              "GITHUB_REF" => "refs/heads/main",
              "GITHUB_REPOSITORY" => "NakamaDevs/koba",
              "GITHUB_OUTPUT" => Path.join(root, "output"),
              "GITHUB_STEP_SUMMARY" => Path.join(root, "summary")
            },
            env
          ),
        stderr_to_stdout: true
      )

    read = &File.read!(Path.join(root, &1))
    calls = String.split(read.("calls"), "\n", trim: true)
    %{text: text, status: status, calls: calls, read: read}
  end

  defp pushes(result), do: Enum.filter(result.calls, &(&1 =~ "docker push"))

  test "K37-AC21 a stable release on main gives its commit", %{tmp_dir: root} do
    result = image(root, "check")
    assert {result.text, result.status} == {"", 0}
    assert result.read.("output") == "commit=#{@commit}\n"
    assert "git merge-base --is-ancestor #{@commit} refs/remotes/origin/main" in result.calls
  end

  test "K37-AC21 a text that is not a stable tag starts no program", %{tmp_dir: root} do
    for tag <- [
          "",
          "main",
          "0.28.0",
          "v0.28",
          "v0.28.0-rc.1",
          "v00.28.0",
          "v0.28.0\nmore",
          "v0.28.0;id",
          "$(id)",
          "--help"
        ],
        part <- ~w(check build publish) do
      result = image(root, part, env: %{"TAG" => tag})
      assert {tag, result.status, result.calls} == {tag, 2, []}
      assert result.text =~ "must be the one of a stable release"
    end
  end

  test "K37-AC21 another release, commit, or branch builds nothing", %{tmp_dir: root} do
    for {env, words} <- [
          {%{"RELEASE" => "v0.28.0 false true"}, "is not a stable release"},
          {%{"RELEASE" => "v0.28.0 true false"}, "is not a stable release"},
          {%{"GH_STATUS" => "1"}, "gives no release"},
          {%{"ON_MAIN" => "1"}, "is not on main"},
          {%{"GITHUB_REF" => "refs/heads/other"}, "only on main"}
        ] do
      result = image(root, "check", env: env)
      assert {result.status, result.read.("output")} == {2, ""}
      assert result.text =~ words
    end
  end

  test "K37-AC22 it publishes both images and gives the digests of the registry", %{tmp_dir: root} do
    result = image(root, "publish")
    assert result.status == 0, result.text

    assert pushes(result) == [
             "docker push ghcr.io/nakamadevs/koba:v0.28.0",
             "docker push ghcr.io/nakamadevs/koba-db:v0.28.0"
           ]

    assert result.read.("output") == "koba=#{@koba}\nkoba-db=#{@db}\n"

    # A token is only in the input of a program, and never in its arguments or in the log.
    assert result.read.("password") == @token
    assert result.read.("input") =~ "Bearer invented.registry-token"
    refute Enum.join(result.calls) <> result.text =~ ~r/invented-github-token|registry-token/
  end

  test "K37-AC22 a tag that exists stops it before the first push", %{tmp_dir: root} do
    for tags <- ["koba\n", "koba-db\n"] do
      result = image(root, "publish", tags: tags)
      assert {result.status, pushes(result)} == {2, []}
      assert result.text =~ "exists already"
    end
  end

  test "K37-AC22 another answer of the registry is not a new tag", %{tmp_dir: root} do
    for answer <- [
          "HTTP/2 401 \\r\\n\\r\\n",
          "HTTP/2 403 \\r\\n\\r\\n",
          "HTTP/2 429 \\r\\n\\r\\n",
          "HTTP/2 500 \\r\\n\\r\\n",
          "HTTP/2 200 \\r\\n\\r\\n",
          " "
        ] do
      result = image(root, "publish", env: %{"ANSWER" => answer})
      assert {answer, result.status, pushes(result)} == {answer, 2, []}
    end
  end

  test "K37-AC22 it stops when the registry has another digest than this run", %{tmp_dir: root} do
    result = image(root, "publish", env: %{"PUSHED" => @db})
    assert result.status == 2
    assert result.read.("output") == ""
    assert length(pushes(result)) == 1
  end

  test "K37-AC22 it checks the origin of both, and then writes both digests", %{tmp_dir: root} do
    result = image(root, "verify")
    assert result.status == 0, result.text

    assert result.calls ==
             for(
               image <- ["koba@#{@koba}", "koba-db@#{@db}"],
               do:
                 "gh attestation verify oci://ghcr.io/nakamadevs/#{image} --repo NakamaDevs/koba " <>
                   "--signer-workflow NakamaDevs/koba/.github/workflows/image.yml " <>
                   "--source-ref refs/heads/main --deny-self-hosted-runners"
             )

    summary = result.read.("summary")
    assert summary =~ "| `KOBA_IMAGE` | `ghcr.io/nakamadevs/koba@#{@koba}` |"
    assert summary =~ "| `KOBA_DB_IMAGE` | `ghcr.io/nakamadevs/koba-db@#{@db}` |"

    failed = image(root, "verify", env: %{"GH_STATUS" => "1"})
    assert failed.status != 0
    assert failed.read.("summary") == ""

    # The workflow makes an attestation for the digest of each image in the registry.
    subjects =
      for %{"uses" => "actions/attest@" <> _, "with" => with} <- steps(),
          do: {with["subject-name"], with["subject-digest"]}

    assert subjects == [
             {"ghcr.io/nakamadevs/koba", "${{ steps.images.outputs.koba }}"},
             {"ghcr.io/nakamadevs/koba-db", "${{ steps.images.outputs.koba-db }}"}
           ]
  end
end
