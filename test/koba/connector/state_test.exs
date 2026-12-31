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

    assert {:ok, %{"last_commit_at" => "none", "repository" => nil, "branch" => "main"} = clone} =
             folder(context, "work/empty")

    assert {:ok, _} = Message.from_computer("folder", %{"id" => "a", "clone" => clone})

    settings = %{folders: [%{name: "one", path: context.app, skip: []}]}
    assert [%{"folder" => "one"}] = State.all(settings, "false")["clones"]
    missing = %{folders: [%{name: "one", path: context.app <> "-missing", skip: []}]}
    assert State.all(missing, "false")["clones"] == []
  end

  test "no commit is not the same as no answer of Git", context do
    git!(context.app, ["worktree", "add", "-q", "--orphan", "-b", "new", ".worktrees/new"])
    branches = Path.join(context.app, ".git/refs/heads")

    # A branch without a commit does not hide the commits of the others.
    git!(context.app, ["branch", "other"])
    git!(context.app, ["symbolic-ref", "HEAD", "refs/heads/empty"])

    assert {:ok, %{"last_commit_at" => "20" <> _, "worktrees" => [%{"last_commit_at" => "none"}]}} =
             folder(context, "work/app")

    # The clone has commits, and `git log` has an error because of a broken branch.
    git!(context.app, ["symbolic-ref", "HEAD", "refs/heads/main"])
    File.write!(Path.join(branches, "other"), "broken")

    assert {:ok, %{"last_commit_at" => nil, "changes" => changes}} = folder(context, "work/app")
    assert is_integer(changes)

    # The same with the branch of the clone, and with a branch that nobody can read.
    File.rm!(Path.join(branches, "other"))
    main = File.read!(Path.join(branches, "main"))
    File.write!(Path.join(branches, "main"), "broken")
    assert {:ok, %{"last_commit_at" => nil}} = folder(context, "work/app")
    File.write!(Path.join(branches, "main"), main)
    File.chmod!(Path.join(branches, "main"), 0)
    assert {:ok, %{"last_commit_at" => nil}} = folder(context, "work/app")
  end

  test "K34-AC7 the work folder of a clone or a worktree can be outside the folders", context do
    outside = Path.join(context.tmp_dir, "outside")
    File.mkdir!(outside)
    for name <- ~w(a b c), do: File.write!(Path.join(outside, name), "private")
    git!(context.app, ["worktree", "add", "-q", "-b", "x", ".worktrees/x"])
    git!(context.app, ["config", "extensions.worktreeConfig", "true"])
    worktree = Path.join(context.app, ".worktrees/x")

    set = fn folder, path -> git!(folder, ["config", "--worktree", "core.worktree", path]) end
    # A link in the folder does not make it a folder of the list.
    File.ln_s!(outside, Path.join(context.folder, "link"))

    for path <- [outside, "../../../outside", Path.join(context.folder, "link")] do
      set.(context.app, path)
      assert {:ok, %{"changes" => nil} = clone} = folder(context, "work/app")
      assert [%{"changes" => 0}] = clone["worktrees"]
      assert clone["last_commit_at"]
    end

    set.(context.app, context.app)
    set.(worktree, outside)

    assert {:ok, %{"changes" => 1, "worktrees" => [%{"changes" => nil}]}} =
             folder(context, "work/app")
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

  defp accepted!(context) do
    state = State.all(context.settings, "false")
    assert {:ok, _} = Message.from_computer("state", Map.put(state, "id", nil))
    Map.new(state["clones"], &{&1["folder"], &1})
  end

  test "K34-AC1 a value that the server refuses does not stop the other clones", context do
    long = Enum.map_join(1..6, "/", fn _ -> String.duplicate("a", 100) end)
    name = String.duplicate("a", 101)

    for {folder, branch} <- [{"long", long}, {"line", "a\u0085b"}] do
      clone = repository!(Path.join(context.folder, folder), "git@github.com:Example/x.git")
      git!(clone, ["worktree", "add", "-q", "--detach", ".worktrees/x"])
      git!(clone, ["symbolic-ref", "HEAD", "refs/heads/" <> branch])
      git!(Path.join(clone, ".worktrees/x"), ["symbolic-ref", "HEAD", "refs/heads/" <> branch])
    end

    repository!(Path.join(context.folder, "name"), "git@github.com:Example/#{name}.git")
    strange = Path.join(context.folder, "name/a\u0085b")
    git!(Path.join(context.folder, "name"), ["worktree", "add", "-q", "-b", "x", strange])

    clones = accepted!(context)
    assert %{"branch" => "main", "repository" => "Example/app"} = clones["work/app"]

    for folder <- ["work/long", "work/line"] do
      assert %{"branch" => nil, "repository" => "Example/x"} = clones[folder]
      assert [%{"branch" => nil}] = clones[folder]["worktrees"]
    end

    assert %{"repository" => nil, "branch" => "main"} = clones["work/name"]
    # This worktree is in the folders, so it is not one outside.
    assert %{"worktrees" => [], "worktrees_outside" => nil} = clones["work/name"]
  end

  test "K34-AC1 a worktree that Git lists two times is there one time", context do
    for name <- ~w(a b),
        do:
          git!(context.app, ["worktree", "add", "-q", "-b", "feat/#{name}", ".worktrees/#{name}"])

    # The folder of `a` is gone, and `b` is now at its place.
    trees = Path.join(context.app, ".worktrees")
    File.rm_rf!(Path.join(trees, "a"))
    File.rename!(Path.join(trees, "b"), Path.join(trees, "a"))

    one = [%{"folder" => "work/app/.worktrees/a", "branch" => "feat/b"}]

    read = fn ->
      for w <- accepted!(context)["work/app"]["worktrees"], do: Map.take(w, ~w(folder branch))
    end

    assert read.() == one
    git!(context.app, ["worktree", "repair", ".worktrees/a"])
    assert length(String.split(git!(context.app, ~w(worktree list)), ".worktrees/a ")) == 3

    # Git repairs the entries in the order of the file system, and the last one gets the folder. This order
    # is not the same on macOS and on Linux. So the folder says which of the two branches it has now.
    branch = String.trim(git!(Path.join(trees, "a"), ~w(symbolic-ref --short HEAD)))
    assert branch in ~w(feat/a feat/b)
    assert read.() == [%{"folder" => "work/app/.worktrees/a", "branch" => branch}]
  end

  test "K34-AC1 an empty line in the path of a worktree does not stop the other clones",
       context do
    other = repository!(Path.join(context.folder, "other"), "git@github.com:Example/other.git")
    git!(context.app, ["worktree", "add", "-q", "-b", "good", ".worktrees/good"])

    # The second name looks like an entry of its own.
    for {name, branch} <- [{"w\n\nz", "x"}, {"v\n\nworktree " <> other, "y"}],
        do: git!(context.app, ["worktree", "add", "-q", "-b", branch, ".worktrees/" <> name])

    clones = accepted!(context)
    assert %{"branch" => "main", "worktrees_outside" => 0} = clones["work/other"]
    # Koba cannot send these names, so the page must not say that it knows all worktrees.
    assert %{"branch" => "main", "worktrees_outside" => nil} = clones["work/app"]
    assert [%{"branch" => "good"}] = clones["work/app"]["worktrees"]
  end

  test "K34-AC7 a worktree outside that Git lists two times counts one time", context do
    [a, b] = for name <- ~w(a b), do: Path.join(context.tmp_dir, "outside-" <> name)
    for path <- [a, b], do: git!(context.app, ["worktree", "add", "-q", path])
    assert accepted!(context)["work/app"]["worktrees_outside"] == 2

    File.rm_rf!(a)
    File.rename!(b, a)
    git!(context.app, ["worktree", "repair", a])
    assert length(String.split(git!(context.app, ~w(worktree list)), "/outside-a ")) == 3
    assert accepted!(context)["work/app"]["worktrees_outside"] == 1
  end

  test "K34-AC7 an old entry of a worktree shows no other repository", context do
    path = Path.join(context.folder, "wt")
    git!(context.app, ["worktree", "add", "-q", "-b", "feat/x", path])
    outside = repository!(Path.join(context.tmp_dir, "outside"), "git@github.com:Example/no.git")

    # The path is now a worktree of a clone outside the folders.
    File.rm_rf!(path)
    git!(outside, ["worktree", "add", "-q", "-b", "private", path])
    assert git!(context.app, ~w(worktree list)) =~ "work/wt"
    assert accepted!(context) |> Map.keys() == ["work/app"]
    assert %{"worktrees" => [], "worktrees_outside" => 0} = accepted!(context)["work/app"]

    # The path is now a clone.
    File.rm_rf!(path)
    repository!(path, "git@github.com:Example/other.git")
    clones = accepted!(context)
    assert %{"worktrees" => [], "worktrees_outside" => 0} = clones["work/app"]
    assert %{"repository" => "Example/other"} = clones["work/wt"]

    # The path is now a normal folder.
    File.rm_rf!(path)
    File.mkdir!(path)
    assert %{"worktrees" => []} = accepted!(context)["work/app"]

    # The path is now the clone itself.
    File.rm_rf!(path)
    File.rename!(context.app, path)
    assert %{"work/wt" => %{"worktrees" => []}} = accepted!(context)
  end

  test "K34-AC7 a clone with the branches of another repository is not in the state", context do
    outside = repository!(Path.join(context.tmp_dir, "outside"), "git@github.com:Example/no.git")

    # The first one is the way of `git-new-workdir`.
    linked = Path.join(context.folder, "linked/.git")
    File.mkdir_p!(linked)
    File.cp!(Path.join(outside, ".git/HEAD"), Path.join(linked, "HEAD"))

    for name <- ~w(config refs objects),
        do: File.ln_s!(Path.join(outside, ".git/" <> name), Path.join(linked, name))

    common = Path.join(context.folder, "common/.git")
    File.mkdir_p!(common)
    File.cp!(Path.join(outside, ".git/HEAD"), Path.join(common, "HEAD"))
    File.write!(Path.join(common, "commondir"), Path.join(outside, ".git") <> "\n")

    # Git reads both.
    for git <- [linked, common],
        do: assert(git!(Path.dirname(git), ~w(log -1 --format=%s)) == "first")

    assert Map.keys(accepted!(context)) == ["work/app"]
  end

  test "K34-AC7 a link in the Git folder does not give the data of another repository", context do
    outside = repository!(Path.join(context.tmp_dir, "outside"), "git@github.com:Example/no.git")
    git!(outside, ["branch", "feat/private"])
    there = Path.join(outside, ".git")
    File.write!(Path.join(there, "config.worktree"), "")
    File.mkdir!(Path.join(there, "worktrees"))

    clone! = fn path, options ->
      File.mkdir_p!(path)
      git!(path, ["init", "-q" | options])
      Path.join(path, ".git")
    end

    tables = clone!.(Path.join(context.tmp_dir, "tables"), ["--ref-format=reftable"])
    commit!(Path.dirname(tables), "first")
    [table | _] = Path.wildcard(Path.join(tables, "reftable/*.ref"))

    link! = fn from, to ->
      File.rm_rf!(to)
      File.mkdir_p!(Path.dirname(to))
      File.ln_s!(from, to)
    end

    for name <- ~w(refs/heads refs/heads/main refs/heads/feat config.worktree worktrees) do
      folder = "links-" <> String.replace(name, "/", "-")
      git = clone!.(Path.join(context.folder, folder), [])
      link!.(Path.join(there, "objects"), Path.join(git, "objects"))
      link!.(Path.join(there, name), Path.join(git, name))
    end

    # Git reads the commit outside.
    assert git!(Path.join(context.folder, "links-refs-heads"), ~w(log -1 --format=%s)) == "first"

    git = clone!.(Path.join(context.folder, "tables"), ["--ref-format=reftable"])
    link!.(Path.join(tables, "reftable"), Path.join(git, "reftable"))
    git = clone!.(Path.join(context.folder, "table"), ["--ref-format=reftable"])
    link!.(table, Path.join(git, "reftable/" <> Path.basename(table)))

    # The link goes to a link in the folders, and that one goes out.
    git = clone!.(Path.join(context.folder, "chain"), [])
    link!.(Path.join(context.folder, "links-refs-heads/.git/refs/heads"), Path.join(git, "refs"))

    clone!.(Path.join(context.folder, "good-tables"), ["--ref-format=reftable"])

    assert Map.keys(accepted!(context)) == ["work/app", "work/good-tables"]
  end

  test "K34-AC7 Git reads nothing in a clone with a link that stays inside", context do
    outside = repository!(Path.join(context.tmp_dir, "outside"), "git@github.com:Example/no.git")
    there = Path.join(outside, ".git")

    unknown = %{
      "repository" => nil,
      "branch" => nil,
      "changes" => nil,
      "last_commit_at" => nil,
      "worktrees" => [],
      "worktrees_outside" => nil
    }

    clone! = fn name, options ->
      path = Path.join(context.folder, name)
      File.mkdir_p!(path)
      git!(path, ["init", "-q" | options])
      git!(path, ["remote", "add", "origin", "git@github.com:Example/x.git"])
      Path.join(path, ".git")
    end

    # The link stays inside, and behind it is a link that goes out.
    git = clone!.("behind", [])
    File.rm_rf!(Path.join(git, "objects"))
    File.ln_s!(Path.join(there, "objects"), Path.join(git, "objects"))
    File.mkdir!(Path.join(context.folder, "data"))
    File.ln_s!(Path.join(there, "refs/heads"), Path.join(context.folder, "data/out"))
    File.ln_s!(Path.join(context.folder, "data"), Path.join(git, "refs/heads/x"))
    # Git reads the commit outside.
    assert git!(Path.dirname(git), ~w(log -1 --branches --format=%s)) == "first"

    # Circles, which a search behind the links would follow.
    File.ln_s!("..", Path.join(clone!.("circle", []), "refs/heads/up"))
    git = clone!.("circle-tables", ["--ref-format=reftable"])
    File.ln_s!("../..", Path.join(git, "reftable/up"))

    # Each name of the rule is a link to its data at another place in the same Git folder.
    names =
      ~w(HEAD config config.worktree packed-refs commondir worktrees refs refs/heads) ++
        ~w(refs/heads/main refs/remotes reftable worktrees/x)

    for name <- names do
      git = clone!.("name-" <> String.replace(name, "/", "-"), [])
      path = Path.join(git, name)
      moved = Path.join(git, "moved")
      File.mkdir_p!(Path.dirname(path))

      cond do
        File.exists?(path) -> File.rename!(path, moved)
        name == "commondir" -> File.write!(moved, ".\n")
        true -> File.mkdir!(moved)
      end

      File.ln_s!(moved, path)
    end

    {app, clones} = context |> accepted!() |> Map.pop!("work/app")
    assert %{"branch" => "main", "changes" => 0, "last_commit_at" => "20" <> _} = app
    assert map_size(clones) == 3 + length(names)

    for {folder, clone} <- clones,
        do: assert(clone == Map.put(unknown, "folder", folder))

    assert folder(context, "work/behind") == {:ok, clones["work/behind"]}
  end

  test "K34-AC7 Git reads nothing in a worktree with a link", context do
    for name <- ~w(x y z),
        do: git!(context.app, ["worktree", "add", "-q", ".worktrees/" <> name])

    entries = Path.join(context.app, ".git/worktrees")
    outside = Path.join(context.tmp_dir, "outside")
    for file <- [outside, Path.join(entries, "x/moved")], do: File.write!(file, "")
    # The first link stays inside, and the second one goes out.
    File.ln_s!("moved", Path.join(entries, "x/config.worktree"))
    File.ln_s!(outside, Path.join(entries, "z/config.worktree"))

    assert %{"branch" => "main", "worktrees" => [x, y]} = accepted!(context)["work/app"]

    assert x == %{
             "folder" => "work/app/.worktrees/x",
             "branch" => nil,
             "changes" => nil,
             "last_commit_at" => nil
           }

    assert %{"folder" => "work/app/.worktrees/y", "branch" => "y", "changes" => 0} = y
  end

  test "K34-AC7 a worktree with the tables of another repository is not in the state", context do
    [app, outside] =
      for path <- [Path.join(context.folder, "tables"), Path.join(context.tmp_dir, "outside")] do
        File.mkdir_p!(path)
        git!(path, ["init", "-q", "--ref-format=reftable"])
        commit!(path, "first")
        path
      end

    for name <- ~w(x y), do: git!(app, ["worktree", "add", "-q", ".worktrees/" <> name])
    git!(outside, ["worktree", "add", "-q", "-b", "private", ".worktrees/x"])
    tables = &Path.join(&1, ".git/worktrees/x/reftable")
    File.rm_rf!(tables.(app))
    File.ln_s!(tables.(outside), tables.(app))

    assert git!(Path.join(app, ".worktrees/x"), ~w(symbolic-ref HEAD)) =~ "private"
    assert [%{"branch" => "y"}] = accepted!(context)["work/tables"]["worktrees"]
  end

  test "K34-AC7 an old entry of a worktree outside whose folder is gone does not count",
       context do
    paths = for name <- ~w(a b), do: Path.join(context.tmp_dir, "outside-" <> name)
    for path <- paths, do: git!(context.app, ["worktree", "add", "-q", path])
    assert accepted!(context)["work/app"]["worktrees_outside"] == 2

    File.rm_rf!(hd(paths))
    assert %{"worktrees" => [], "worktrees_outside" => 1} = accepted!(context)["work/app"]
  end

  test "K34-AC7 a worktree of a submodule belongs to it, also with a relative path", context do
    library = repository!(Path.join(context.tmp_dir, "library"), "git@github.com:Example/l.git")
    git!(context.app, ["submodule", "add", "-q", library, "library"])
    git!(Path.join(context.app, "library"), ["worktree", "add", "-q", "-b", "x", "../wt"])
    file = Path.join(context.app, "wt/.git")
    assert File.read!(file) =~ "/modules/library/worktrees/wt"

    for text <- [File.read!(file), "gitdir: ../.git/modules/library/worktrees/wt\n"] do
      File.write!(file, text)
      clone = accepted!(context)["work/app/library"]
      assert [%{"folder" => "work/app/wt", "branch" => "x"}] = clone["worktrees"]
    end

    # As a folder of the file, both are not in the state, because their Git folder is outside.
    for name <- ~w(library wt) do
      settings = %{folders: [%{name: "one", path: Path.join(context.app, name), skip: []}]}
      assert State.all(settings, "false")["clones"] == []
    end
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
    names = ["one", "two.x=y", "Three", ""]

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

  test "K34-AC12 a filter with a name that is not UTF-8 does not start", context do
    program = program!(context)
    File.write!(Path.join(context.app, ".gitattributes"), "file.txt filter=a" <> <<255>> <> "\n")
    config = Path.join(context.app, ".git/config")
    text = "[filter \"a" <> <<255>> <> "\"]\n\tclean = #{program}\n"
    File.write!(config, text, [:append])
    File.touch!(Path.join(context.app, "file.txt"), 1_700_000_000)

    # Koba cannot give this name to Git again, so it does not look for changes.
    assert {:ok, %{"changes" => nil, "branch" => "main"}} = folder(context, "work/app")
    refute started?(context)

    git!(context.app, ["status", "--porcelain"])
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

  @tag timeout: 120_000
  test "a named pipe in the place of a file of Git does not stop the read", context do
    pipe! = fn path ->
      File.mkdir_p!(Path.dirname(path))
      {_, 0} = System.cmd("mkfifo", [path])
    end

    pipe!.(Path.join(context.folder, "pipe/.git"))
    linked = Path.join(context.folder, "linked/.git")
    File.mkdir_p!(Path.dirname(linked))
    File.ln_s!("../pipe/.git", linked)

    # Here Git has an entry of a worktree, and its folder has a pipe now.
    git!(context.app, ["worktree", "add", "-q", "-b", "x", ".worktrees/x"])
    file = Path.join(context.app, ".worktrees/x/.git")
    File.rm!(file)
    pipe!.(file)

    common = repository!(Path.join(context.folder, "common"), "git@github.com:Example/c.git")
    pipes = [Path.join(context.folder, "pipe/.git"), file, Path.join(common, ".git/commondir")]
    pipe!.(List.last(pipes))

    # Git also reads `commondir`, and it has a limit. A good Git needs seconds on a computer with much other work.
    limits = %{git: 10_000, clone: 60_000}
    read = Task.async(fn -> with_log(fn -> State.all(context.settings, "false", limits) end) end)
    result = Task.yield(read, 50_000)

    # Nothing can stop a read of a pipe, and then no other test can use a file. This gives it an end.
    if result == nil do
      for pipe <- pipes do
        {:ok, writer} = :file.open(pipe, [:raw, :read, :write])
        :ok = :file.delete(pipe, [:raw])
        :file.close(writer)
      end

      Task.shutdown(read, :brutal_kill)
    end

    assert {:ok, {state, log}} = result
    clones = Map.new(state["clones"], &{&1["folder"], &1})
    assert %{"branch" => "main", "worktrees" => []} = clones["work/app"]
    assert %{"branch" => nil, "worktrees_outside" => nil} = clones["work/common"]
    refute clones["work/pipe"] || clones["work/linked"]
    assert log =~ "Koba skips #{Path.join(context.folder, "pipe")}"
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

  @tag timeout: 120_000
  test "a Git that hangs has a limit, and the other clones are complete", context do
    slow = repository!(Path.join(context.folder, "slow"), "git@github.com:Example/slow.git")
    pipe = Path.join(context.tmp_dir, "pipe")
    {_, 0} = System.cmd("mkfifo", [pipe])
    # Each Git waits for the text of this file, and nobody writes it.
    File.write!(Path.join(slow, ".git/config"), "[include]\n\tpath = #{pipe}\n", [:append])

    # The good clone must end in the same limit, also on a computer with much other work.
    [%{git: 20_000, clone: 80_000}, %{git: 80_000, clone: 20_000}]
    |> Enum.map(&Task.async(fn -> State.all(context.settings, "false", &1) end))
    |> Task.await_many(100_000)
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
