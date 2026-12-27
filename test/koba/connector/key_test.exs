defmodule Koba.Connector.KeyTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias Koba.Connector.Key

  setup {Koba.FolderFixture, :folder}

  test "K34-AC3 each computer has its own private key", %{tmp_dir: home} do
    other = Path.join(home, "other")
    File.mkdir_p!(other)
    assert {:error, "This computer has no key." <> _} = Key.read(home)

    {:ok, key} = Key.new(home)
    {:ok, other_key} = Key.new(other)
    assert key != other_key and byte_size(Base.url_decode64!(key, padding: false)) == 32

    # The present key changes only when the server knows the new one.
    assert {:error, "This computer has no key." <> _} = Key.read(home)
    :ok = Key.accept(home)
    assert Key.read(home) == {:ok, key}
    assert File.ls!(Path.join(home, ".koba")) == ["connector-key"]
    assert (File.stat!(Path.join(home, ".koba/connector-key")).mode &&& 0o777) == 0o600
    assert (File.stat!(Path.join(home, ".koba")).mode &&& 0o777) == 0o700

    {:ok, new} = Key.new(home)
    assert Key.read(home) == {:ok, key}
    Key.forget(home)
    {:ok, newer} = Key.new(home)
    :ok = Key.accept(home)
    assert Key.read(home) == {:ok, newer} and newer != new
  end

  test "K34-AC3 a key that another user can use is refused, and is not in the error", context do
    home = context.tmp_dir
    {:ok, key} = Key.new(home)
    :ok = Key.accept(home)
    file = Path.join(home, ".koba/connector-key")

    refused = fn reason ->
      assert {:error, text} = Key.read(home)
      assert text =~ reason
      refute text =~ key
    end

    for mode <- [0o640, 0o604, 0o620, 0o602] do
      File.chmod!(file, mode)
      refused.("another user")
    end

    File.chmod!(file, 0o600)
    File.chmod!(Path.dirname(file), 0o777)
    refused.("another user")
    File.chmod!(Path.dirname(file), 0o700)

    File.rename!(file, file <> ".old")
    File.ln_s!(file <> ".old", file)
    refused.("not a normal file")
    File.rm!(file)

    File.write!(file, key <> key)
    File.chmod!(file, 0o600)
    refused.("no key of Koba")
  end
end
