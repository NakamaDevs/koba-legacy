defmodule Koba.Releases.CommandsTest do
  @moduledoc "The commands of a repository for a release. See `docs/specs/k86-release-in-the-queue.md`."
  use Koba.DataCase, async: false

  import Koba.ReleaseFixture

  alias Koba.Releases.Commands

  @good "Version: mix.exs\nCheck: mise run checks\n"

  test "K86-AC9 the names, the necessary lines, and the errors" do
    assert {:ok, commands} = Commands.parse(@good)
    assert commands == %{"version" => ["mix.exs"], "check" => "mise run checks"}

    assert {:ok, %{"version" => ["a", "b/VERSION"]}} =
             Commands.parse("Version: a\n\nVersion: b/VERSION\nCheck: x\n")

    for {text, reason} <- [
          {"", "has no line `Version:`"},
          {"Version: a", "has no line `Check:`"},
          {@good <> "Deploy: x", "does not know the line `Deploy: x`"},
          {@good <> "Some words", "does not know the line `Some words`"},
          {@good <> "Check: y", "has `Check:` more than one time"},
          {@good <> "Build:", "has nothing after `Build:`"},
          {@good <> "Users: many", "`Users:` can only be `none`"},
          {@good <> "Update: x", "needs `Build:`, `Running:` and `Back:`"},
          {"Version: ../a\nCheck: x", "must be in the repository"},
          {"Version: /a\nCheck: x", "must be in the repository"}
        ] do
      assert {:error, error} = Commands.parse(text)
      assert error =~ reason
      assert error =~ ".koba/release.md"
    end
  end

  test "K86-AC9 the file of Koba itself is correct" do
    assert {:ok, commands} = ".koba/release.md" |> File.read!() |> Commands.parse()
    assert commands["version"] == ["mix.exs"]
    assert commands["users"] == "none"
    assert commands["update"] =~ "local.pl switch"
  end

  test "K86-AC9 the commands come from the default branch of the server" do
    context = koba!()
    Koba.ProgramFixture.write(context.clone, ".koba/release.md", "Version: x\nCheck: evil\n")
    assert {:ok, %{"check" => check}} = Commands.read(context.repository)
    assert check =~ "part.sh check"

    push!(context, %{".koba/release.md" => "Check: x\n"})
    assert {:error, text} = Commands.read(context.repository)
    assert text =~ "has no line `Version:`"

    Koba.GitFixture.git!(context.clone, ~w(rm -q .koba/release.md))
    push!(context, %{"other" => "x"})
    assert {:error, text} = Commands.read(context.repository)
    assert text =~ "has no file .koba/release.md"
    assert text =~ "`Version:` and `Check:`"
    assert {:error, "Koba knows no clone of example/none"} = Commands.read("example/none")
  end

  test "K86-AC15 what refuses the automatic mode" do
    context = koba!()
    assert Commands.automatic(context.repository) == :ok

    refused = fn files, reason ->
      push!(context, files)
      assert {:error, text} = Commands.automatic(context.repository)
      assert text =~ reason
      Koba.GitFixture.git!(context.clone, ~w(reset -q --hard HEAD~1))
      Koba.GitFixture.git!(context.clone, ~w(push -q -f origin HEAD:main))
      Koba.GitFixture.git!(context.clone, ~w(fetch -q origin))
      assert Commands.automatic(context.repository) == :ok
    end

    refused.(%{".koba/release.md" => commands(context, ["Users"])}, "`Users: none`")
    refused.(%{".koba/release.md" => "Wrong"}, "does not know the line")
    refused.(%{".koba/steps/17.md" => "Program: x"}, "a deployment")
    refused.(%{"apps/web/.koba/steps/18.md" => "Ask the store"}, "an approval")
    refused.(%{".nakama/delivery.json" => ~s({"mode":"collaborative"})}, "asks for an approval")
    refused.(%{".nakama/delivery.json" => "broken"}, "asks for an approval")
    push!(context, %{".nakama/delivery.json" => ~s({"mode":"solo"})})
    assert Commands.automatic(context.repository) == :ok
  end
end
