defmodule Koba.TabProgramTest do
  @moduledoc "The program `tab` of a step, with a tab of Rex. See issue #34."
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  # A program with the name `rex`. It gives the text of the file `output`, and it knows no closed block.
  @rex """
  #!/bin/sh
  home=$(dirname "$0")
  case "$1 $2" in
    "capture "*) cat "$home/output" ;;
    "block close") touch "$home/closed" ;;
    "block call") [ -e "$home/closed" ] && exit 1; echo '{}' ;;
  esac
  """

  setup %{tmp_dir: home} do
    File.write!(Path.join(home, "rex"), @rex)
    File.chmod!(Path.join(home, "rex"), 0o755)

    start = %{event: "start", name: "big", kind: "rex", session: "s1", id: "b1", hash: "", at: 1}
    File.write!(Path.join(home, "tabs.jsonl"), Jason.encode!(start) <> "\n")
    :ok
  end

  defp tab(home, words) do
    script = Path.expand("../../priv/work/tab.pl", __DIR__)

    System.cmd("perl", [script | words],
      env: [{"KOBA_TAB_HOME", home}, {"PATH", home <> ":" <> System.get_env("PATH")}],
      stderr_to_stdout: true
    )
  end

  test "K34 a read of long lines has at most 8,000 bytes with the line end", %{tmp_dir: home} do
    line = String.duplicate("x", 500)
    File.write!(Path.join(home, "output"), String.duplicate(line <> "\n", 100))

    assert {text, 0} = tab(home, ["read", "big"])
    assert byte_size(text) == 8_000
    assert String.ends_with?(text, "x\n")

    # A short output stays as it is.
    File.write!(Path.join(home, "output"), "one\ntwo\n")
    assert {"one\ntwo\n", 0} = tab(home, ["read", "big"])
  end

  test "K34 the stop of a tab of Rex prints no warning", %{tmp_dir: home} do
    assert {"The tab big stopped.\n", 0} = tab(home, ["stop", "big"])
    assert {"The tab big already ended.\n", 0} = tab(home, ["stop", "big"])
  end
end
