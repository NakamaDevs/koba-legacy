defmodule Koba.Computers.MessageTest do
  @moduledoc "The fixed list of messages. See decisions 18 to 20 of `docs/specs/k34-many-computers.md`."
  use ExUnit.Case, async: true

  alias Koba.Computers.Message

  @worktree %{
    "folder" => "work/app/.worktrees/x",
    "branch" => "feat/x",
    "changes" => 1,
    "last_commit_at" => "2026-12-27T10:00:00Z"
  }
  @clone %{
    "folder" => "work/app",
    "repository" => "example/app",
    "branch" => "main",
    "changes" => 0,
    "last_commit_at" => nil,
    "worktrees" => [@worktree],
    "worktrees_outside" => 0
  }
  @state %{"id" => nil, "version" => "0.26.0", "rex" => "works", "clones" => [@clone]}

  test "K34-AC6 the computer knows three messages" do
    assert Message.from_server("read", %{"id" => "a-1"}) == {:ok, {:read, "a-1"}}

    assert Message.from_server("read_folder", %{"id" => "a", "folder" => "work/app"}) ==
             {:ok, {:read_folder, "a", "work/app"}}

    assert Message.from_server("replaced", %{}) == {:ok, :replaced}
  end

  test "K34-AC6 the computer refuses each other message, and does not repeat it" do
    for name <- ["run", "start", "stop", "push", "", "READ", nil, 1, %{}] do
      assert Message.from_server(name, %{"id" => "a", "command" => "secret"}) ==
               {:error, "a", "unknown_message"}
    end

    for {name, fields, id} <- [
          {"read", %{}, nil},
          {"read", nil, nil},
          {"read", [], nil},
          {"read", "a", nil},
          {"read", %{"id" => nil}, nil},
          {"read", %{"id" => 1}, nil},
          {"read", %{"id" => "a b"}, nil},
          {"read", %{"id" => "a\n"}, nil},
          {"read", %{"id" => String.duplicate("a", 65)}, nil},
          {"read", %{"id" => "a", "command" => "x"}, "a"},
          {"read_folder", %{"id" => "a"}, "a"},
          {"read_folder", %{"folder" => "work/app"}, nil},
          {"read_folder", %{"id" => "a", "folder" => nil}, "a"},
          {"read_folder", %{"id" => "a", "folder" => ["work"]}, "a"},
          {"read_folder", %{"id" => "a", "folder" => "a\0b"}, "a"},
          {"read_folder", %{"id" => "a", "folder" => <<255>>}, "a"},
          {"read_folder", %{"id" => "a", "folder" => "work", "x" => 1}, "a"},
          {"replaced", %{"id" => "a"}, "a"}
        ] do
      assert Message.from_server(name, fields) == {:error, id, "wrong_message"}
    end
  end

  test "K34-AC14 the server knows four messages" do
    hash = String.duplicate("a", 64)
    assert Message.from_computer("add", %{"key_hash" => hash}) == {:ok, {:add, hash}}
    assert {:ok, {:state, nil, %{clones: [@clone]}}} = Message.from_computer("state", @state)

    assert Message.from_computer("folder", %{"id" => "a", "clone" => @clone}) ==
             {:ok, {:folder, "a", @clone}}

    for reason <- ~w(unknown_message wrong_message unknown_folder file_error read_failed),
        do:
          assert(
            Message.from_computer("refused", %{"id" => nil, "reason" => reason}) ==
              {:ok, {:refused, nil, reason}}
          )

    clone = %{@clone | "last_commit_at" => "none"}
    assert {:ok, _} = Message.from_computer("folder", %{"id" => "a", "clone" => clone})

    # A number can be not known.
    clone = %{@clone | "changes" => nil, "worktrees_outside" => nil}
    assert {:ok, _} = Message.from_computer("folder", %{"id" => "a", "clone" => clone})
  end

  test "K34-AC14 one wrong field refuses the complete message" do
    # A name with HTML is a correct name, and the page shows it as text.
    html = put_in(@clone["branch"], "<script>alert(1)</script>")
    assert {:ok, _} = Message.from_computer("state", %{@state | "clones" => [html]})

    clones =
      [
        "text",
        nil,
        Map.delete(@clone, "branch"),
        Map.put(@clone, "remote", "https://token@example.test"),
        %{@clone | "changes" => "1"},
        %{@clone | "changes" => -1},
        %{@clone | "changes" => 1.5},
        %{@clone | "branch" => "a\0b"},
        %{@clone | "branch" => 1},
        %{@clone | "repository" => "https://example.test/a/b"},
        %{@clone | "last_commit_at" => "yesterday"},
        %{@clone | "worktrees" => nil},
        %{@clone | "worktrees" => [Map.put(@worktree, "files", ["a"])]},
        %{@clone | "worktrees" => [@worktree, @worktree]},
        %{@clone | "worktrees_outside" => "1"}
      ] ++
        for folder <- ["", "/etc", "work/../x", "..", "work//a", "work/", ".", nil, "a\nb"],
            do: %{@clone | "folder" => folder}

    for clone <- clones do
      assert Message.from_computer("state", %{@state | "clones" => [@clone, clone]}) ==
               {:error, "wrong_message"}

      assert Message.from_computer("folder", %{"id" => "a", "clone" => clone}) ==
               {:error, "wrong_message"}
    end

    for {name, fields} <- [
          {"state", Map.put(@state, "computer", "another-id")},
          {"state", Map.delete(@state, "rex")},
          {"state", %{@state | "rex" => "on"}},
          {"state", %{@state | "version" => "0.26.0\n"}},
          {"state", %{@state | "version" => 1}},
          {"state", %{@state | "id" => 1}},
          {"state", %{@state | "clones" => %{}}},
          {"state", %{@state | "clones" => [@clone, @clone]}},
          {"state", {:binary, "x"}},
          {"folder", %{"id" => nil, "clone" => @clone}},
          {"refused", %{"id" => "a", "reason" => "my own text"}},
          {"add", %{"key_hash" => "short"}},
          {"add", %{"key_hash" => String.duplicate("a", 64), "name" => "x"}}
        ],
        do: assert(Message.from_computer(name, fields) == {:error, "wrong_message"})

    assert Message.from_computer("run", %{}) == {:error, "unknown_message"}
  end
end
