defmodule Koba.GitHub.TokenTest do
  @moduledoc "A false `gh` has two accounts. The active one is `other`."
  use Koba.DataCase, async: false

  import Koba.ProgramFixture, only: [program: 3]

  alias Koba.GitHub.Token

  @names ~w(PATH GITHUB_TOKEN GH_TOKEN)

  setup do
    bin = Path.join(System.tmp_dir!(), "koba-token-#{System.unique_integer([:positive])}")
    File.mkdir_p!(bin)
    before = for name <- @names, do: {name, System.get_env(name)}
    account = Application.get_env(:koba, :github_account)

    on_exit(fn ->
      File.rm_rf(bin)
      Application.put_env(:koba, :github_account, account)

      for {name, value} <- before,
          do: if(value, do: System.put_env(name, value), else: System.delete_env(name))
    end)

    program(bin, "gh", """
    case "$*" in
      "auth token") echo token-other ;;
      "auth token --user example-user") echo token-example ;;
      *) echo "no oauth token found" >&2; exit 1 ;;
    esac
    """)

    System.put_env("PATH", bin <> ":" <> System.get_env("PATH"))
    for name <- ~w(GITHUB_TOKEN GH_TOKEN), do: System.delete_env(name)
    :ok
  end

  defp account(name), do: Application.put_env(:koba, :github_account, name)

  test "K230-AC1 the named account wins over the active one" do
    account("example-user")
    assert Token.read() == "token-example"
  end

  test "K230-AC2 without the setting, the active account is used" do
    account(nil)
    assert Token.read() == "token-other"
    assert Token.environment() == []
  end

  test "K230-AC3 an account that gh does not know is an error with its name" do
    account("nobody")
    assert_raise RuntimeError, ~r/account nobody/, fn -> Token.read() end
  end

  test "K230-AC4 Git gets the token of the named account" do
    account("example-user")
    assert Token.environment() == [{"GH_TOKEN", "token-example"}]
  end

  test "K230-AC1 a token in the environment wins" do
    account("example-user")
    System.put_env("GITHUB_TOKEN", "given")
    assert Token.read() == "given"
    assert Token.environment() == [{"GITHUB_TOKEN", "given"}]
  end

  test "K230-AC5 K230-AC6 a run on this computer gets only the name, and another computer nothing" do
    account("example-user")

    run = %Koba.Work.Run{
      id: Ecto.UUID.generate(),
      number: "7",
      title: "Search",
      repository: "example/repo"
    }

    input = &Koba.Work.Evidence.input(&1, 3, [], "main", [])
    assert input.(run).github_account == "example-user"
    refute inspect(input.(run)) =~ "token-example"
    refute Map.has_key?(input.(%{run | server: "other-computer"}), :github_account)
    account(nil)
    refute Map.has_key?(input.(run), :github_account)
  end
end
