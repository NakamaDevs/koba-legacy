defmodule Koba.ToolInputTest do
  @moduledoc "The arguments of the tools of MCP. See `docs/specs/k33-use-koba-through-mcp.md`."
  use ExUnit.Case, async: true

  alias Koba.Api.ToolInput

  @ticket %{"repository" => "example/repo", "number" => "7"}

  defp check(tool, arguments), do: ToolInput.check(%{name: tool}, arguments, %{})
  defp input(tool, input), do: check(tool, %{"input" => input})

  test "K33-AC10 good arguments stay as they are" do
    for tool <- [:status, :tickets, :questions], arguments <- [%{}, %{"input" => %{}}] do
      assert check(tool, arguments) == {:ok, %{"input" => %{}}}
    end

    repository = %{"repository" => " example/repo"}
    assert input(:tickets, repository) == {:ok, %{"input" => repository}}
    assert input(:ticket, @ticket) == {:ok, %{"input" => @ticket}}

    all = %{"kind" => "fix", "place" => "rex", "step" => 7, "message" => "Größe\n'x'"}
    assert input(:start, Map.merge(@ticket, all)) == {:ok, %{"input" => Map.merge(@ticket, all)}}
  end

  test "K52-AC9 the tool page checks its own arguments" do
    assert check(:page, %{}) == {:ok, %{"input" => %{}}}
    good = %{"name" => "tickets", "part" => "tickets", "offset" => 0, "cycle" => "all"}
    assert input(:page, good) == {:ok, %{"input" => good}}

    for wrong <- [%{"name" => "SECRET"}, %{"SECRET" => 1}, %{"name" => "log", "item" => "7"}] do
      assert {:error, "wrong_arguments: " <> text} = input(:page, wrong)
      refute text =~ "SECRET"
    end

    assert {:error, _} = check(:page, %{"name" => "home"})
  end

  test "K33-AC4 a whole number becomes a text" do
    for tool <- [:ticket, :start],
        do: assert(input(tool, %{@ticket | "number" => 7}) == {:ok, %{"input" => @ticket}})
  end

  test "K33-AC10 a wrong argument is an error without its value" do
    ticket = fn changes -> Map.merge(@ticket, changes) end

    wrong =
      for(
        tool <- [:status, :tickets, :ticket, :questions, :start],
        arguments <- [
          %{"repository" => "SECRET"},
          %{"input" => ticket.(%{}), "SECRET" => 1},
          %{"input" => nil},
          %{"input" => "SECRET"},
          %{"input" => [@ticket]},
          %{"input" => ticket.(%{"SECRET" => 1})}
        ],
        do: {tool, arguments}
      ) ++
        for(
          tool <- [:tickets, :ticket, :start],
          name <- [nil, "", " ", "\u00a0", 7, ["SECRET"], "SECRET\0", <<"SECRET", 255>>],
          do:
            {tool,
             %{
               "input" =>
                 if(tool == :tickets,
                   do: %{"repository" => name},
                   else: ticket.(%{"repository" => name})
                 )
             }}
        ) ++
        for(
          tool <- [:ticket, :start],
          number <- [nil, "", " ", 7.0, 7.5, true, ["SECRET"], %{}, "SECRET\0"],
          do: {tool, %{"input" => ticket.(%{"number" => number})}}
        ) ++
        for(
          tool <- [:ticket, :start],
          input <- [%{}, Map.delete(@ticket, "number"), Map.delete(@ticket, "repository")],
          do: {tool, %{"input" => input}}
        ) ++
        for(
          field <- [
            %{"kind" => "SECRET"},
            %{"kind" => nil},
            %{"place" => "SECRET"},
            %{"place" => nil},
            %{"step" => "7"},
            %{"step" => 7.0},
            %{"step" => 0},
            %{"step" => 21},
            %{"step" => nil},
            %{"message" => ""},
            %{"message" => nil},
            %{"message" => "SECRET\0"},
            %{"server" => "SECRET"},
            %{"may_push" => true}
          ],
          do: {:start, %{"input" => ticket.(field)}}
        ) ++ [{:ticket, %{"input" => ticket.(%{"step" => 7})}}]

    for {tool, arguments} <- wrong do
      assert {_, _, {:error, "wrong_arguments: " <> text}} =
               {tool, arguments, check(tool, arguments)}

      refute text =~ "SECRET"
    end
  end
end
