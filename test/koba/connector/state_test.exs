defmodule Koba.Connector.StateTest do
  @moduledoc "What a computer says about its folders. All clones are invented."
  use ExUnit.Case, async: true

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
end
