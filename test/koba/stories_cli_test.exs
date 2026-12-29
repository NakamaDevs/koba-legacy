defmodule Koba.Stories.CLITest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureIO
  alias Koba.Stories.CLI

  @input """
  # Morning
  ```story
  Story: J23 Return to a run
  When I wake up,
    I want to see what shipped,
    so I can close the app.
    Checks: K82-AC3
  ```
  """
  @checks """
  ```gherkin
  Scenario: K82-AC3 Read the result
    Given an outcome
    When I check the server
    Then I see an exact revision
  ```
  """

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "koba-story-" <> Base.url_encode64(:crypto.strong_rand_bytes(12))
      )

    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    paths = [Path.join(dir, "morning walk.md"), Path.join(dir, "examples.md")]
    File.write!(hd(paths), @input)
    File.chmod!(hd(paths), 0o640)
    File.write!(List.last(paths), @checks)
    %{paths: paths, source: hd(paths), tmp_dir: dir}
  end

  test "K83-AC1 K83-AC5 lint and format check leave both files unchanged", %{
    paths: paths,
    source: path
  } do
    assert capture_io(fn -> assert CLI.run(["lint" | paths]) == 0 end) =~ "2 files"
    check = capture_io(fn -> assert CLI.run(["format", "--check" | paths]) == 1 end)
    assert check =~ "#{path}:4:"
    assert check =~ "[format]"
    assert File.read!(path) == @input
    assert File.read!(List.last(paths)) == @checks
  end

  test "K83-AC3 write needs an explicit flag and preserves permission bits", %{
    paths: paths,
    source: path
  } do
    capture_io(fn -> assert CLI.run(["format" | paths]) == 2 end)
    assert File.read!(path) == @input
    capture_io(fn -> assert CLI.run(["format", "--write" | paths]) == 0 end)
    assert File.read!(path) == String.replace(@input, "When I wake", "  When I wake")
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o640
    modified = File.stat!(path).inode
    capture_io(fn -> assert CLI.run(["format", "--write" | paths]) == 0 end)
    assert File.stat!(path).inode == modified
    capture_io(fn -> assert CLI.run(["format", "--check" | paths]) == 0 end)
  end

  test "K83-AC4 errors in later files prevent all edits", %{
    paths: paths,
    source: path,
    tmp_dir: dir
  } do
    last = Path.join(dir, "later.md")
    File.write!(last, @input)
    message = capture_io(fn -> assert CLI.run(["format", "--write" | paths ++ [last]]) == 1 end)
    assert message =~ "#{last}:3:"
    assert message =~ "[duplicate-id]"
    assert File.read!(path) == @input
    assert File.read!(last) == @input
  end

  test "K83-AC4 links, directories and missing files cannot cause partial formatting", %{
    paths: paths,
    source: path,
    tmp_dir: dir
  } do
    link = Path.join(dir, "linked.md")
    File.ln_s!(path, link)

    for target <- [link, dir, Path.join(dir, "missing.md")] do
      capture_io(fn -> assert CLI.run(["format", "--write" | paths ++ [target]]) == 1 end)
      assert File.read!(path) == @input
    end

    assert {:ok, ^path} = File.read_link(link)
  end

  test "K83-AC4 a hard link prevents any edit", %{paths: paths, source: path, tmp_dir: dir} do
    alias_path = Path.join(dir, "alias.md")
    File.ln!(path, alias_path)
    assert capture_io(fn -> assert CLI.run(["format", "--write" | paths]) == 1 end) =~ "[file]"
    assert File.read!(path) == @input and File.read!(alias_path) == @input
  end

  test "K83-AC4 invalid text cannot cause a partial write", %{
    paths: paths,
    source: path,
    tmp_dir: dir
  } do
    other = Path.join(dir, "invalid.md")
    File.write!(other, <<255, 0>>)
    log = capture_io(fn -> assert CLI.run(["format", "--write" | paths ++ [other]]) == 1 end)
    assert log =~ "#{other}:1: [input]"
    assert File.read!(path) == @input
  end

  test "K83-AC5 bad options cannot turn into writes", %{source: path} do
    for args <- [
          [],
          ["format", "--yes", path],
          ["format", "--check", "--write", path],
          ["lint", "--write", path]
        ] do
      assert capture_io(fn -> assert CLI.run(args) == 2 end) =~ "Usage"
      assert File.read!(path) == @input
    end
  end

  test "K83-AC4 a directory link must not redirect a write", %{
    paths: [source, checks],
    tmp_dir: dir
  } do
    File.ln_s!(dir, Path.join(dir, "shortcut"))
    redirected = Path.join([dir, "shortcut", Path.basename(source)])

    assert capture_io(fn -> assert CLI.run(["format", "--write", redirected, checks]) == 1 end) =~
             "[file]"

    assert File.read!(source) == @input
  end

  test "K83-AC4 use a short temporary name and ignore a new read time", %{
    paths: paths,
    tmp_dir: dir
  } do
    long = Path.join(dir, String.duplicate("y", 240) <> ".md")
    File.write!(long, String.replace(@input, "J23", "J24"))
    File.touch!(long, {{2000, 1, 1}, {0, 0, 0}})
    capture_io(fn -> assert CLI.run(["format", "--write" | paths ++ [long]]) == 0 end)
    assert File.read!(long) =~ "  When I wake up,"
    assert Enum.sort(File.ls!(dir)) == Enum.sort(Enum.map(paths ++ [long], &Path.basename/1))
  end

  test "K83-AC4 reading a file must not count as changing its content", %{paths: paths} do
    File.touch!(hd(paths), {{2000, 1, 1}, {0, 0, 0}})
    capture_io(fn -> assert CLI.run(["format", "--write" | paths]) == 0 end)
  end

  test "K83-AC4 two spellings of one path name one file", %{paths: [story | rest]} do
    again = Path.dirname(story) <> "/./" <> Path.basename(story)
    refute again == story
    capture_io(fn -> assert CLI.run(["lint", story, again | rest]) == 0 end)
  end
end
