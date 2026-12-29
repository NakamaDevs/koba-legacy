defmodule Koba.Outbox.GitFixture do
  @moduledoc "A bare Git origin only under the test folder. Each receipt is a blob with a single ref."

  import Koba.GitFixture, only: [git!: 2]
  alias Koba.Outbox.Fixture

  def create(key) do
    root = folder(key)
    File.mkdir!(root)
    git!(root, ~w(init -q --bare))
    root
  end

  def lookup(_key, :offline), do: {:error, :unavailable}

  def lookup(key, _) do
    root = folder(key)

    if File.dir?(root) do
      case git!(root, ["for-each-ref", "--format=%(objectname)", ref(key)]) do
        "" -> {:error, :not_found}
        digest -> Jason.decode(git!(root, ["cat-file", "blob", digest]))
      end
    else
      {:error, :unavailable}
    end
  end

  def deliver(_, mode) when mode in [:offline, :lost_before], do: {:error, :unknown}

  def deliver(entry, mode) do
    key = entry["id"]
    root = folder(key)
    receipt = Fixture.build(entry, mode)
    file = Path.join(root, "receipt.json")
    File.write!(file, Jason.encode!(receipt), [:exclusive])
    object = git!(root, ["hash-object", "-w", file])

    git!(root, [
      "update-ref",
      "--create-reflog",
      ref(key),
      object,
      String.duplicate("0", byte_size(object))
    ])

    if mode == :lost_after, do: {:error, :unknown}, else: {:ok, receipt}
  end

  defp ref(key), do: "refs/koba/" <> key

  defp folder(key) do
    true = key =~ ~r/\A[0-9a-f]{64}\z/
    Path.join(System.tmp_dir!(), "outbox-" <> key)
  end
end
