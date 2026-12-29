defmodule Koba.Computers.Inventory do
  @moduledoc """
  The clones reported by connectors. A row identifies a copy, never permission to run work.
  See K57. The page and the read API use the same projection.
  """

  alias Koba.Computers.Message

  # The connector sends a full inventory every five minutes.
  @max_age 600

  def rows(computers, connected, now \\ DateTime.utc_now()) do
    online = MapSet.new(connected)

    rows =
      for computer <- computers,
          state = computer.state,
          clone <- state.clones,
          Message.folder?(clone["folder"]) do
        %{
          computer_id: computer.id,
          computer: computer.name,
          connected: MapSet.member?(online, computer.id),
          root: hd(String.split(clone["folder"], "/", parts: 2)),
          folder: clone["folder"],
          repository: clone["repository"],
          rex: state.rex,
          version: state.version,
          read_at: state.read_at
        }
      end

    # Count before filtering. A filter cannot remove the ambiguity of another copy.
    counts = Enum.frequencies_by(rows, &key/1)

    rows
    |> Enum.map(fn row ->
      copies = if row.repository, do: Map.fetch!(counts, key(row)), else: 0
      Map.merge(row, %{copies: copies, status: status(row, now)})
    end)
    |> Enum.sort_by(&{is_nil(&1.repository), key(&1), &1.computer, &1.folder})
  end

  def filter(rows, root, query) do
    q = query |> String.trim() |> String.downcase()

    Enum.filter(rows, fn row ->
      (root == "" or row.root == root) and (q == "" or String.contains?(key(row), q))
    end)
  end

  defp key(row), do: String.downcase(row.repository || "")

  defp status(row, now) do
    cond do
      not row.connected -> :offline
      is_nil(row.read_at) or DateTime.diff(now, row.read_at) >= @max_age -> :stale
      match?({:incompatible, _}, Koba.Computers.Compatibility.check(row.version)) -> :incompatible
      row.rex != "works" -> :no_rex
      is_nil(row.repository) -> :unknown_repository
      true -> :inventory_only
    end
  end

  def label(:offline), do: "Offline"
  def label(:stale), do: "Old inventory"
  def label(:incompatible), do: "Other version of Koba"
  def label(:no_rex), do: "Rex unavailable"
  def label(:unknown_repository), do: "Unknown repository"
  def label(:inventory_only), do: "Inventory only"
end
