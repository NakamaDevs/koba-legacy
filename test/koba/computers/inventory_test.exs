defmodule Koba.Computers.InventoryTest do
  use ExUnit.Case, async: true

  alias Koba.Computers.Inventory

  @now ~U[2026-12-29 10:15:00Z]

  defp node_info(id, clones, rex \\ "works", read \\ @now) do
    %{
      id: id,
      key_hash: "not-for-the-list",
      name: "Computer #{id}",
      state: %{
        read_at: read,
        # The version of this Koba. A computer with another version is `:incompatible` (#127).
        version: to_string(Application.spec(:koba, :vsn)),
        rex: rex,
        clones: for({folder, name} <- clones, do: %{"repository" => name, "folder" => folder})
      }
    }
  end

  test "K57-AC1 a repeated name never selects a computer or merges two folders" do
    one = node_info("one", [{"work/app", "Example/App"}, {"lab/app", "example/app"}])
    two = node_info("two", [{"work/app", "example/app"}, {"lab/other", nil}])
    rows = Inventory.rows([one, two, %{state: nil}], ["one", "two"], @now)
    assert length(rows) == 4
    assert MapSet.size(MapSet.new(rows, &{&1.computer_id, &1.folder})) == 4
    refute inspect(rows) =~ "not-for-the-list"
    copies = Inventory.filter(rows, "", "EXAMPLE/app")
    assert length(copies) == 3
    assert Enum.all?(copies, &(&1.copies == 3 and &1.status == :inventory_only))
    assert length(Inventory.filter(rows, "work", "app")) == 2

    assert [%{copies: 0, repository: nil, status: :unknown_repository}] =
             Enum.filter(rows, &is_nil(&1.repository))

    assert Inventory.filter(rows, "missing", "") == []
  end

  test "K57-AC2 a connection does not prove that the inventory is fresh or Rex is available" do
    pairs = [{"work", "example/app"}]
    info = node_info("one", pairs)
    assert [%{status: :offline, root: "work"}] = Inventory.rows([info], [], @now)
    assert [%{status: :inventory_only}] = Inventory.rows([info], ["one"], @now)
    assert [%{status: :stale}] = Inventory.rows([info], ["one"], DateTime.add(@now, 601))

    for rex <- ~w(off not_installed) do
      assert [%{status: :no_rex}] = Inventory.rows([node_info("one", pairs, rex)], ["one"], @now)
    end
  end
end
