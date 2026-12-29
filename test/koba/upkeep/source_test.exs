defmodule Koba.Upkeep.SourceTest do
  use Koba.DataCase, async: false

  import Koba.BoardFixture

  alias Koba.Upkeep.{Http, Source}

  @repository "example/repo"

  test "K44-AC1 the read has all pages of both kinds, and no request writes" do
    items =
      for(n <- 1..5, do: issue(n)) ++ [pull(6, closes: [2]), pull(7), pull(8, state: "MERGED")]

    github = github!(items)
    {:ok, source} = Source.all(@repository, rules())

    assert Enum.map(source.items, & &1["number"]) == Enum.to_list(1..7)
    assert length(source.labels) == 3
    assert %{"id" => "B", "field" => "F"} = source.board

    assert %{"kind" => "pull", "closes" => ["example/repo#2"], "status" => "Todo"} =
             Enum.at(source.items, 5)

    assert changes(github) == []
  end

  test "without a rule about the board, Koba does not ask for it" do
    github = github!([issue(1)])
    {:ok, source} = Source.all(@repository, rules(%{"board" => nil}))
    assert source.board == nil
    assert [%{"status" => nil, "board_item" => nil}] = source.items
    refute "BoardProject" in Enum.map(requests(github), &elem(&1, 0))
  end

  test "one page that fails gives no read, and a missing right has its name" do
    text =
      "Your token has not been granted the required scopes to execute this query. The 'projectV2' field " <>
        "requires one of the following scopes: ['read:project'], but your token has only been granted the: ['repo'] scopes."

    second = fn
      "BoardIssues", %{"after" => "2"}, _ -> {:http, 502}
      _, _, _ -> nil
    end

    github = github!(for(n <- 1..3, do: issue(n)), github: [break: second])
    assert {:error, "GitHub gave no good answer (HTTP 502)"} = Source.all(@repository, rules())

    set(github,
      break: fn operation, _, _ ->
        operation == "BoardProject" && {:error, "INSUFFICIENT_SCOPES", text}
      end
    )

    assert {:error, message} = Source.all(@repository, rules())
    assert message == "The sign-in of Koba misses this right on GitHub: read:project"
  end

  test "a file, and one that is not there" do
    github!([])
    assert {:ok, "{" <> _} = Source.file(@repository, ".koba/board.json")
    assert {:ok, nil} = Source.file(@repository, "NONE.md")
  end

  test "an error of GitHub says what it means for a run" do
    github = github!([issue(1)])

    for {answer, kind} <- [
          {{:http, 401}, :stop},
          {{:http, 403}, :stop},
          {{:http, 500}, :lost},
          {:down, :lost},
          {{:error, "RATE_LIMITED", "API rate limit exceeded"}, :stop},
          {{:error, "FORBIDDEN", "Resource not accessible by personal access token"}, :stop},
          {{:error, "UNPROCESSABLE", "This one is locked"}, :refused},
          {{:error, nil, "Something went wrong while executing your query."}, :lost}
        ] do
      set(github, break: fn _, _, _ -> answer end)
      assert {^kind, text} = Http.write("mutation { updateIssue(input: {}) { id } }", %{})
      assert is_binary(text)
    end
  end

  test "a test without the false GitHub cannot ask the real one" do
    Application.delete_env(:koba, :tracker_options)
    assert {:stop, "A test must not" <> _} = Http.read("query BoardItem { id }", %{})
  end

  test "the copy of an item has no text" do
    github!([issue(1, body: "A private text")])
    {:ok, %{items: [item]}} = Source.all(@repository, rules())
    refute inspect(Source.copy(item)) =~ "private"
  end
end
