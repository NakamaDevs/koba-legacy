defmodule Koba.Connector.StateTest do
  @moduledoc "What a computer says about its folders. All clones are invented."
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import Koba.GitFixture

  alias Koba.Computers.Message
  alias Koba.Connector.State

  setup {Koba.FolderFixture, :folder}

  # A false program that writes each start in a file.
  setup %{tmp_dir: root} do
    program = Path.join(root, "false-program")
    File.write!(program, "#!/bin/sh\necho \"$@\" >> #{root}/starts\n")
    File.chmod!(program, 0o755)
    folder = Path.join(root, "work")
    app = repository!(Path.join(folder, "app"), "git@github.com:Example/app.git")
    settings = %{folders: [%{name: "work", path: folder, skip: ["old"]}]}
    %{app: app, folder: folder, program: program, settings: settings}
  end

  defp folder(context, name), do: State.folder(context.settings, name)

  test "K34-AC1 gives the clones and the worktrees with their changes", context do
    git!(context.app, ["worktree", "add", "-q", "-b", "feat/x", ".worktrees/x"])
    File.write!(Path.join(context.app, ".worktrees/x/new.txt"), "x")
    repository!(Path.join(context.folder, "old"), "git@github.com:Example/old.git")

    state = State.all(context.settings, context.program)
    assert {:ok, _} = Message.from_computer("state", Map.put(state, "id", nil))
    assert state["rex"] == "works"

    assert [
             %{
               "folder" => "work/app",
               "repository" => "Example/app",
               "branch" => "main",
               "changes" => changes,
               "worktrees_outside" => 0,
               "worktrees" => [
                 %{"folder" => "work/app/.worktrees/x", "branch" => "feat/x", "changes" => 1}
               ]
             }
           ] = state["clones"]

    # The folder `.worktrees` is a new file of the clone.
    assert changes == 1
    assert folder(context, "work/app") == {:ok, hd(state["clones"])}
    assert State.all(context.settings, "no-such-program")["rex"] == "not_installed"
    assert State.all(context.settings, "false")["rex"] == "off"
  end

  test "a clone without a commit, and a folder that is a clone", context do
    empty = Path.join(context.folder, "empty")
    File.mkdir_p!(empty)
    git!(empty, ["init", "-q"])

    assert {:ok, %{"last_commit_at" => nil, "repository" => nil, "branch" => "main"}} =
             folder(context, "work/empty")

    settings = %{folders: [%{name: "one", path: context.app, skip: []}]}
    assert [%{"folder" => "one"}] = State.all(settings, "false")["clones"]
    missing = %{folders: [%{name: "one", path: context.app <> "-missing", skip: []}]}
    assert State.all(missing, "false")["clones"] == []
  end

  test "K34-AC7 a name that is not on the list starts no program", context do
    outside = repository!(Path.join(context.tmp_dir, "outside"), "git@github.com:Example/no.git")
    repository!(Path.join(context.folder, "old"), "git@github.com:Example/old.git")
    File.ln_s!(outside, Path.join(context.folder, "link"))
    # The data of Git is in another place.
    File.mkdir!(Path.join(context.folder, "data"))
    File.ln_s!(Path.join(outside, ".git"), Path.join(context.folder, "data/.git"))
    # Git would run this program there.
    for path <- [outside, context.app],
        do: git!(path, ["config", "core.fsmonitor", "touch #{context.tmp_dir}/started; false"])

    for name <- [
          "work",
          "work/link",
          "work/data",
          "work/old",
          "work/missing",
          "work/app/",
          "work/./app",
          "work/../outside",
          "../outside",
          "app",
          outside,
          context.app,
          "~/work/app",
          ""
        ],
        do: assert(folder(context, name) == {:error, "unknown_folder"})

    assert {:ok, _} = folder(context, "work/app")

    assert ["work/app"] =
             for(c <- State.all(context.settings, "false")["clones"], do: c["folder"])

    refute File.exists?(Path.join(context.tmp_dir, "started"))
  end

  test "K34-AC7 a worktree outside the folders is only a number", context do
    outside = Path.join(context.tmp_dir, "private-place")
    git!(context.app, ["worktree", "add", "-q", "-b", "private-branch", outside])
    # A link in the folder does not make it a worktree of the folder.
    hidden = Path.join(context.tmp_dir, "hidden")
    File.mkdir!(hidden)
    File.ln_s!(hidden, Path.join(context.folder, "link"))
    git!(context.app, ["worktree", "add", "-q", "-b", "linked", context.folder <> "/link/w"])

    assert {:ok, %{"worktrees" => [], "worktrees_outside" => 2} = clone} =
             folder(context, "work/app")

    refute inspect(clone) =~ "private"
    refute inspect(clone) =~ "linked"
  end

  test "K34-AC7 the folder of the file can be below a link", context do
    git!(context.app, ["worktree", "add", "-q", "-b", "feat/x", ".worktrees/x"])
    link = Path.join(context.tmp_dir, "link")
    File.ln_s!(context.folder, link)
    settings = %{folders: [%{name: "work", path: link, skip: []}]}

    assert {:ok, %{"worktrees" => [_], "worktrees_outside" => 0}} =
             State.folder(settings, "work/app")
  end

  test "K34-AC9 no secret and no absolute path is in the state", context do
    token = "invented-token-1234"

    git!(context.app, ["remote", "set-url", "origin", "https://x:#{token}@github.com/Example/app"])

    commit!(context.app, "message #{token}")
    File.write!(Path.join(context.app, "file-#{token}.txt"), "content #{token}")
    other = repository!(Path.join(context.folder, "other"), "https://#{token}@example.test/a/b")
    git!(other, ["config", "user.password", token])

    text = context.settings |> State.all(context.program) |> Jason.encode!()
    assert text =~ "Example/app"
    refute text =~ token
    refute text =~ context.tmp_dir
    refute text =~ "example.test"
  end

  test "K34-AC12 a read changes no file of a clone, and only looks at the server", context do
    git!(context.app, ["worktree", "add", "-q", "-b", "feat/x", ".worktrees/x"])
    # The index has an old time for this file, so a normal status would write it again.
    File.touch!(Path.join(context.app, "file.txt"), 1_700_000_000)

    files = fn ->
      for path <- Path.wildcard(context.folder <> "/**", match_dot: true),
          File.regular?(path),
          into: %{},
          do: {path, {File.read!(path), File.stat!(path, time: :posix).mtime}}
    end

    before = files.()
    State.all(context.settings, context.program)
    folder(context, "work/app")
    assert files.() == before
    assert File.read!(context.tmp_dir <> "/starts") == "server status --autostart=false\n"
  end

  # A program that writes its start in a file, and then gives its input.
  defp started?(context), do: File.exists?(Path.join(context.tmp_dir, "started"))

  defp program!(context, more \\ "cat") do
    path = Path.join(context.tmp_dir, "named-program")
    File.write!(path, "#!/bin/sh\ntouch #{context.tmp_dir}/started\n#{more}\n")
    File.chmod!(path, 0o755)
    path
  end

  test "K34-AC12 no filter of a clone starts, also not in a submodule", context do
    program = program!(context)
    # A name of a filter can have each character.
    names = ["one", "two.x=y", "Three"]

    text = Enum.map_join(names, "", &"#{&1}.txt filter=#{&1}\n")
    File.write!(Path.join(context.app, ".gitattributes"), text)
    for name <- names, do: File.write!(Path.join(context.app, name <> ".txt"), "x")
    git!(context.app, ["add", "."])
    git!(context.app, ["commit", "-q", "-m", "filters"])
    library = repository!(Path.join(context.tmp_dir, "library"), "git@github.com:Example/l.git")
    git!(context.app, ["submodule", "add", "-q", library, "library"])
    git!(context.app, ["commit", "-q", "-m", "library"])
    git!(Path.join(context.app, "library"), ["config", "core.fsmonitor", program])

    for name <- names,
        kind <- ["clean", "smudge", "process"],
        do: git!(context.app, ["config", "filter.#{name}.#{kind}", program])

    for name <- names, do: git!(context.app, ["config", "filter.#{name}.required", "true"])
    # With a new time, Git compares the content again.
    for name <- names,
        do: File.touch!(Path.join(context.app, name <> ".txt"), 1_700_000_000)

    assert {:ok, %{"changes" => 0}} = folder(context, "work/app")
    refute started?(context)
    File.write!(Path.join(context.app, "one.txt"), "other")
    assert {:ok, %{"changes" => 1}} = folder(context, "work/app")
    refute started?(context)

    # Without the protection, Git starts it, and has an error because it is no real filter.
    catch_error(git!(context.app, ["status", "--porcelain"]))
    assert started?(context)
  end

  test "K34-AC9 K34-AC12 the program for signatures does not start", context do
    program = program!(context, "echo 'gpg: Good signature from Secret Name' >&2")
    git!(context.app, ["config", "gpg.program", program])
    git!(context.app, ["config", "log.showSignature", "true"])
    tree = git!(context.app, ["rev-parse", "HEAD^{tree}"])

    File.write!(Path.join(context.tmp_dir, "commit"), """
    tree #{tree}
    author Test <test@example.test> 1700000000 +0000
    committer Test <test@example.test> 1700000000 +0000
    gpgsig -----BEGIN PGP SIGNATURE-----
     invented
     -----END PGP SIGNATURE-----

    signed
    """)

    file = Path.join(context.tmp_dir, "commit")
    commit = git!(context.app, ["hash-object", "-t", "commit", "-w", file])
    git!(context.app, ["reset", "-q", "--hard", commit])
    git!(context.app, ["worktree", "add", "-q", "-b", "feat/x", ".worktrees/x"])

    assert {:ok, %{"last_commit_at" => "2023-11-14T22:13:20" <> _, "worktrees" => [worktree]}} =
             folder(context, "work/app")

    assert "2023-11-14T22:13:20" <> _ = worktree["last_commit_at"]
    refute started?(context)

    # Without the protection, Git starts it.
    assert git!(context.app, ["log", "-1", "--format=%cI"]) =~ "Secret Name"
  end

  test "one `.git` that nobody can read does not end the read of the others", context do
    git = Path.join(context.folder, "closed/.git")
    File.mkdir_p!(Path.dirname(git))
    File.write!(git, "gitdir: /nowhere\n")
    File.chmod!(git, 0)

    {state, log} = with_log(fn -> State.all(context.settings, "false") end)
    assert [%{"folder" => "work/app"}] = state["clones"]
    assert log =~ "Koba skips #{Path.dirname(git)}"
  end

  test "without an answer of Git, a number is not known", context do
    git!(context.app, ["worktree", "add", "-q", "-b", "feat/x", ".worktrees/x"])
    File.write!(Path.join(context.app, ".git/index"), "broken")

    # Git must not look for a clone above this one.
    broken = Path.join(context.app, "broken")
    File.mkdir_p!(Path.join(broken, ".git"))

    state = State.all(context.settings, "false")
    assert {:ok, _} = Message.from_computer("state", Map.put(state, "id", nil))

    assert [
             %{"folder" => "work/app", "changes" => nil, "branch" => "main"} = app,
             %{"folder" => "work/app/broken", "changes" => nil, "worktrees_outside" => nil} =
               empty
           ] = state["clones"]

    assert app["last_commit_at"]
    assert [%{"changes" => 0}] = app["worktrees"]
    assert %{"branch" => nil, "repository" => nil, "last_commit_at" => nil} = empty
  end

  test "a Git that hangs has a limit, and the other clones are complete", context do
    slow = repository!(Path.join(context.folder, "slow"), "git@github.com:Example/slow.git")
    pipe = Path.join(context.tmp_dir, "pipe")
    {_, 0} = System.cmd("mkfifo", [pipe])
    # Each Git waits for the text of this file, and nobody writes it.
    File.write!(Path.join(slow, ".git/config"), "[include]\n\tpath = #{pipe}\n", [:append])

    [%{git: 3_000, clone: 60_000}, %{git: 60_000, clone: 3_000}]
    |> Enum.map(&Task.async(fn -> State.all(context.settings, "false", &1) end))
    |> Task.await_many(30_000)
    |> Enum.each(fn state ->
      assert [%{"changes" => 0}, %{"folder" => "work/slow", "changes" => nil} = clone] =
               state["clones"]

      assert clone["worktrees_outside"] == nil
      assert {:ok, _} = Message.from_computer("state", Map.put(state, "id", nil))
    end)
  end

  test "K34-AC7 a skip and a folder with another case or a link are the same folder", context do
    repository!(Path.join(context.folder, "old"), "git@github.com:Example/old.git")
    git!(context.app, ["worktree", "add", "-q", "-b", "x", Path.join(context.folder, "old/x")])
    File.ln_s!("old", Path.join(context.folder, "link"))

    read = fn path, skip ->
      settings = %{folders: [%{name: "work", path: path, skip: skip}]}
      State.all(settings, "false")["clones"]
    end

    assert [%{"folder" => "work/app", "worktrees" => [], "worktrees_outside" => 1}] =
             read.(context.folder, ["link"])

    # Only a disk that ignores the case, as on macOS, finds these names.
    if File.exists?(Path.join(context.folder, "OLD")) do
      assert [%{"folder" => "work/app", "worktrees" => [], "worktrees_outside" => 1}] =
               read.(context.folder, ["OLD"])

      upper = Path.join(context.tmp_dir, "WORK")
      assert [%{"worktrees" => [%{"folder" => "work/old/x"}]}, _old] = read.(upper, [])
      assert [%{"worktrees" => []}] = read.(upper, ["Old"])
    end
  end
end
