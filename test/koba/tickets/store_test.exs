defmodule Koba.Tickets.StoreTest do
  use ExUnit.Case, async: true

  alias Koba.Tickets.{Finding, Issue, Store}

  defp dump(number, body) do
    issue = %Issue{
      number: number,
      title: "Synthetic",
      url: "https://example.test/7",
      created_at: ~U[2026-12-14 08:00:00Z],
      body: body
    }

    Store.dump(issue, %Finding{state: :new, rule: "not_started"})
  end

  defp parts(number, body), do: Store.load(dump(number, body)).parts

  test "K19-AC2 the text of a ticket names its parts" do
    assert parts(7, "Goal\r\n\r\nParts: apps/web, apps/api/\r\nMore") == ["apps/web", "apps/api"]
    assert parts("APP-7", "Parts: apps/web,, apps/web") == ["apps/web"]
  end

  test "K19-AC4 a ticket without the line has no parts" do
    assert parts(7, "The line `Parts: apps/web` in a sentence") == []
    assert parts(7, "Parts:\napps/web") == []
    assert parts(7, nil) == []
  end

  test "K39-AC8 keeps whose ticket it is, and its priority" do
    old = dump(7, nil)
    assert %{assigned: nil, priority: nil} = Store.load(Map.drop(old, ["assigned", "priority"]))

    for assigned <- [:me, :other, :nobody, nil] do
      issue = %Issue{
        number: 7,
        title: "Synthetic",
        url: "u",
        created_at: ~U[2026-12-14 08:00:00Z],
        assigned: assigned,
        priority: 2
      }

      saved = issue |> Store.dump(%Finding{state: :new, rule: "x"}) |> Jason.encode!()
      assert %{assigned: ^assigned, priority: 2} = saved |> Jason.decode!() |> Store.load()
    end
  end

  test "a ticket that an older Koba saved has no parts" do
    assert 7 |> dump("Parts: apps/web") |> Map.delete("parts") |> Store.load() |> Map.get(:parts) ==
             []
  end
end
