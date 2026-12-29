defmodule Koba.FailedReadsTest do
  use ExUnit.Case, async: true

  alias Koba.FailedReads

  test "K53-AC2 no text when each read is good" do
    assert FailedReads.text([{"example/app", :ok}]) == nil
    assert FailedReads.text([]) == nil
  end

  test "K53-AC2 each repository that failed has its reason, and the same reason is there one time" do
    results = [
      {"example/app", {:error, {:http, 502}}},
      {"example/good", :ok},
      {"example/web", {:error, {:graphql, ["Resource not accessible by personal access token"]}}},
      {"example/api", {:error, {:http, 502}}}
    ]

    assert FailedReads.text(results) ==
             "3 of 4 repositories failed. example/app, example/api: no answer (HTTP 502). " <>
               "example/web: the access was refused: Resource not accessible by personal access token."
  end

  test "K53-AC2 at most 10 names" do
    results = for n <- 1..13, do: {"example/r#{n}", {:error, {:http, 500 + rem(n, 2)}}}
    text = FailedReads.text(results)
    assert length(Regex.scan(~r{example/r}, text)) == 10
    assert text =~ "13 of 13"
    assert text =~ "And 3 more."
  end

  test "K53-AC2 a reason that a person can use" do
    for {reason, text} <- [
          {"This server has no GITHUB_TOKEN", "This server has no GITHUB_TOKEN"},
          {:no_linear_key, "there is no key for Linear"},
          {{:http, 401}, "the key or the token is not valid (HTTP 401)"},
          {{:http, 403}, "the access was refused (HTTP 403)"},
          {{:http, 418}, "HTTP 418"},
          {{:request, "timeout"}, "no connection: timeout"},
          {{:graphql, ["Could not resolve to a Repository with the name 'example/app'."]},
           "the repository was not found, or the token cannot see it"},
          {{:graphql, ["One.", "Two"]}, "an error in the answer: One. Two"},
          {{:save, 7, :closed},
           "ticket 7 was not saved and shows old data, because the save failed"}
        ] do
      assert FailedReads.reason({:error, reason}) == text
    end

    long = String.duplicate("x", 900)
    assert String.length(FailedReads.reason({:error, {:graphql, [long]}})) <= 300
  end
end
