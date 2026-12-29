defmodule Koba.UnplacedTest do
  use Koba.DataCase, async: false

  alias Koba.Tickets.Ticket
  alias Koba.{Unplaced, Workspace}

  setup {Koba.FolderFixture, :folder}

  @shop %{"id" => "p9", "name" => "Shop"}

  defp found(number, project, aliases \\ []),
    do: %{
      "number" => number,
      "aliases" => aliases,
      "title" => "Synthetic #{number}",
      "url" => "https://example.test/#{number}",
      "project" => project
    }

  defp observe(tickets), do: Unplaced.observe(fn _config -> {:ok, tickets} end)

  defp ticket(number, aliases \\ []),
    do: %Ticket{number: number, aliases: aliases, title: "T", url: "u", finding: nil}

  test "there is nothing before the first read" do
    assert Unplaced.report([]) == %{count: 0, in_cycle: 0, groups: [], read_at: nil}
  end

  test "K39-AC5 one group for each project, the largest first, and no project last" do
    :ok =
      observe([
        found("EX-10", nil),
        found("EX-9", nil),
        found("EX-8", nil),
        found("EX-1", %{"id" => "p2", "name" => "Blog"}),
        found("EX-3", @shop),
        found("EX-2", @shop)
      ])

    report = Unplaced.report([])
    assert report.count == 6

    assert Enum.map(
             report.groups,
             &{&1.project["name"], Enum.map(&1.tickets, fn t -> t.number end)}
           ) ==
             [{"Shop", ["EX-2", "EX-3"]}, {"Blog", ["EX-1"]}, {nil, ["EX-8", "EX-9", "EX-10"]}]

    assert [%{text: text}, _, %{text: nil}] = report.groups
    assert Jason.decode!(text) == @shop
  end

  test "K39-AC5 a ticket that has a repository is not there, also with an old number" do
    :ok = observe([found("EX-1", nil), found("EX-2", nil, ["OLD-2"]), found("EX-3", nil)])
    tickets = [ticket("EX-1"), ticket("OLD-2"), ticket(3)]
    assert [%{tickets: [%{number: "EX-3"}]}] = Unplaced.report(tickets).groups
  end

  test "K39-AC5 a project that is now in the file goes away at once", %{tmp_dir: root} do
    :ok = observe([found("EX-1", @shop)])
    path = Path.join(root, "koba.json")

    File.write!(
      path,
      Jason.encode!(%{
        schema_version: 1,
        repositories: [%{repository: "example-org/shop", linear_projects: [@shop]}]
      })
    )

    :ok = Workspace.read_config(path)
    assert Unplaced.report([]).count == 0
  end

  test "K39-AC6 an error keeps the last tickets and their time" do
    :ok = observe([found("EX-1", nil)])
    before = Unplaced.report([])
    assert before.read_at
    assert Unplaced.observe(fn _ -> {:error, {:http, 500}} end) == {:error, {:http, 500}}
    assert Unplaced.report([]) == before

    # The page has its own text about the key.
    assert {:ok, "There is no Linear key"} =
             Unplaced.observe(fn _ -> {:error, :no_linear_key} end)

    assert Unplaced.report([]) == before
    :ok = observe([])
    assert Unplaced.report([]).count == 0
  end
end
