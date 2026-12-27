defmodule Koba.ConnectorDocsTest do
  @moduledoc "The texts of `docs/specs/k34-many-computers.md`, and what does not change without a connector."
  use ExUnit.Case, async: true

  alias Koba.Connector.Settings

  setup {Koba.FolderFixture, :folder}

  # The lines of a paragraph, without their ends.
  defp text(file), do: file |> File.read!() |> String.replace(~r/\s+/, " ")

  test "K34-AC19 README.md has the commands and the limit", %{tmp_dir: home} do
    readme = text("README.md")
    assert readme =~ "mise exec -- mix koba.connector --add mise exec -- mix koba.connector "
    assert readme =~ "a connector from another address is not possible"
    assert readme =~ "`~/.koba/connector-key`"

    # The example of the file is a correct one.
    [_, example] = Regex.run(~r/```json\n(\s*\{\s*"server".*?)```/s, File.read!("README.md"))
    File.mkdir!(Path.join(home, ".koba"))
    File.write!(Path.join(home, ".koba/connector.json"), example)
    assert {:ok, %{server: %{port: 4150}, folders: [%{name: "work"}]}} = Settings.read(home)
  end

  test "K34-AC19 AGENTS.md has the rule for agents" do
    assert text("AGENTS.md") =~
             ~r/an agent must not press "Add a computer" or "Remove" in a real Koba.*without the yes of the owner/
  end

  test "K34-AC15 the client of the connection was a package of Koba before" do
    lock = File.read!("mix.lock")
    assert lock =~ ~s("websockex": {:hex, :websockex, "0.5.2")
    # `req_llm` needs it, also without a connector.
    assert lock =~ ~r/^  "req_llm": .*\{:websockex, /m
  end
end
