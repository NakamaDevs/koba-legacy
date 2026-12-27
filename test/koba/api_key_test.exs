defmodule Koba.ApiKeyTest do
  @moduledoc "The file of the key. See `docs/specs/k29-use-koba-from-outside.md`."
  # Not async: the home folder is a setting.
  use ExUnit.Case, async: false

  import Bitwise
  import ExUnit.CaptureLog
  import Koba.ApiFixture

  alias Koba.Api.Key

  setup do
    home = home!()
    %{folder: Path.join(home, ".koba"), key_file: Path.join(home, ".koba/api-key")}
  end

  defp mode(path), do: File.stat!(path).mode &&& 0o777

  test "K29-AC12 the start makes a private file, and a second server uses it", context do
    # The folder can be there with another mode, from an earlier version.
    File.mkdir_p!(context.folder)
    File.chmod!(context.folder, 0o755)

    assert Key.start() == :ignore
    assert mode(context.folder) == 0o700
    assert mode(context.key_file) == 0o600
    text = File.read!(context.key_file)
    assert byte_size(Base.url_decode64!(String.trim(text), padding: false)) == 32
    assert File.ls!(context.folder) == ["api-key"]

    assert Key.start() == :ignore
    assert File.read!(context.key_file) == text
    assert File.ls!(context.folder) == ["api-key"]
    assert Key.check(String.trim(text)) == :ok
  end

  test "K29-AC12 servers that start at the same time have the same key", context do
    1..8
    |> Task.async_stream(fn _ -> Key.create() end, max_concurrency: 8)
    |> Enum.each(&assert(&1 == {:ok, :ok}))

    assert File.ls!(context.folder) == ["api-key"]
    assert Key.check(String.trim(File.read!(context.key_file))) == :ok
  end

  test "K29-AC12 an error does not stop the start of Koba", context do
    File.write!(context.folder, "This is not a folder")
    assert capture_log(fn -> assert Key.start() == :ignore end) =~ "could not make the key"
  end

  test "K29-AC13 a file that is missing, empty, or not private refuses each key", context do
    refused = fn key, reason ->
      for given <- [key, "", nil, "wrong"] do
        log = capture_log(fn -> assert Key.check(given) == :error end)
        assert log =~ reason
        refute log =~ key
      end
    end

    refused.("no-key-is-there", "is missing")

    :ok = Key.create()
    key = String.trim(File.read!(context.key_file))
    assert Key.check(key) == :ok

    for mode <- [0o640, 0o604, 0o620, 0o602] do
      File.chmod!(context.key_file, mode)
      refused.(key, "another user")
    end

    File.chmod!(context.key_file, 0o600)
    File.chmod!(context.folder, 0o777)
    refused.(key, "another user")
    File.chmod!(context.folder, 0o700)
    assert Key.check(key) == :ok

    File.rename!(context.key_file, context.key_file <> ".old")
    File.ln_s!(context.key_file <> ".old", context.key_file)
    refused.(key, "is not a normal file")

    File.rm!(context.key_file)

    for text <- ["", "\n", "short", key <> "\n" <> key] do
      File.write!(context.key_file, text)
      File.chmod!(context.key_file, 0o600)
      refused.(key, "has no key of Koba")
    end
  end

  test "K29-AC13 a wrong key gives no reason in the log" do
    :ok = Key.create()

    assert capture_log(fn ->
             for given <- [nil, "", "wrong"], do: assert(Key.check(given) == :error)
           end) == ""
  end
end
