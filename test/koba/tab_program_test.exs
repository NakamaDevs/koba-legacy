defmodule Koba.TabProgramTest do
  @moduledoc "The program `tab` of a step, with a tab of Rex. See issue #34."
  use ExUnit.Case, async: true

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

  # A folder of this test only. The folder of ExUnit is in the checkout (K30-AC3).
  setup do
    home = Path.join(System.tmp_dir!(), "koba-tab-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    on_exit(fn -> File.rm_rf(home) end)

    File.write!(Path.join(home, "rex"), @rex)
    File.chmod!(Path.join(home, "rex"), 0o755)

    start = %{event: "start", name: "big", kind: "rex", session: "s1", id: "b1", hash: "", at: 1}
    File.write!(Path.join(home, "tabs.jsonl"), Jason.encode!(start) <> "\n")
    %{home: home}
  end

  defp tab(home, words) do
    script = Path.expand("../../priv/work/tab.pl", __DIR__)

    System.cmd("perl", [script | words],
      env: [{"KOBA_TAB_HOME", home}, {"PATH", home <> ":" <> System.get_env("PATH")}],
      stderr_to_stdout: true
    )
  end

  test "K34 a read of long lines has at most 8,000 bytes with the line end", %{home: home} do
    line = String.duplicate("x", 500)
    File.write!(Path.join(home, "output"), String.duplicate(line <> "\n", 100))

    assert {text, 0} = tab(home, ["read", "big"])
    assert byte_size(text) == 8_000
    assert String.ends_with?(text, "x\n")

    # A short output stays as it is.
    File.write!(Path.join(home, "output"), "one\ntwo\n")
    assert {"one\ntwo\n", 0} = tab(home, ["read", "big"])
  end

  test "K34 the stop of a tab of Rex prints no warning", %{home: home} do
    assert {"The tab big stopped.\n", 0} = tab(home, ["stop", "big"])
    assert {"The tab big already ended.\n", 0} = tab(home, ["stop", "big"])
  end
end
