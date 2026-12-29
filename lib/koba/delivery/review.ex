defmodule Koba.Delivery.Review do
  @moduledoc """
  Facts about the attempts of a ticket that the evidence timeline and the read API show (#139): a failure
  and its correction side by side, the attempts that worked at the same time, the Rex location of each
  attempt, and where a file of the evidence is.

  All functions read saved records. None calls Rex, a tracker, or a model, and none acts.
  """
  import Ecto.Query, only: [from: 2]
  alias Koba.Inspection.Location
  alias Koba.Repo
  alias Koba.Work.Attempt

  @failures ~w(failed returned base changes_needed)
  @revisions ["commit", "checked revision", "reviewed revision"]
  # More rows than this make no useful list of pairs.
  @most 200

  @doc """
  The newest failure that a later attempt of the same step corrected, or nil. `rows` are from
  `Koba.Work.History.read/1`, the newest first. `before` is the failure, `after` is the attempt that
  passed, and `fixes` counts the corrections between them.
  """
  def correction(rows) do
    Enum.find_value(rows, fn passed ->
      with false <- passed.old,
           "done" <- passed.state,
           %{} = failed <- failure_before(rows, passed) do
        between =
          Enum.count(rows, fn row ->
            row.run_id == passed.run_id and row.kind == "fix" and
              row.sequence > failed.sequence and row.sequence < passed.sequence
          end)

        %{before: side(failed), after: side(passed), fixes: between}
      else
        _ -> nil
      end
    end)
  end

  defp failure_before(rows, passed) do
    rows
    |> Enum.filter(
      &(&1.run_id == passed.run_id and &1.step == passed.step and &1.state in @failures and
          &1.sequence < passed.sequence)
    )
    |> Enum.max_by(& &1.sequence, fn -> nil end)
  end

  defp side(row) do
    %{
      id: row.id,
      run_id: row.run_id,
      run: row.run,
      step: row.step,
      name: row.name,
      attempt: row.attempt,
      state: row.state,
      at: row.finished_at || row.started_at,
      text: row.summary || reason(row.items),
      revision: revision(row.items)
    }
  end

  defp reason(items) do
    if item = Enum.find(items, &(&1.status in ["missing", "failed"])), do: item.label
  end

  defp revision(items) do
    Enum.find_value(@revisions, fn kind ->
      if item = Enum.find(items, &(&1.kind == kind)), do: item.label
    end)
  end

  @doc """
  The pairs of attempts that worked at the same time, the newest first. An attempt without an end
  works until `now`. An attempt and its replacement in the same step can be a pair, and so can two runs.
  """
  def overlaps(rows, now \\ DateTime.utc_now()) do
    rows = rows |> Enum.filter(& &1.started_at) |> Enum.take(@most)

    for {one, index} <- Enum.with_index(rows),
        other <- Enum.drop(rows, index + 1),
        overlap?(one, other, now) do
      %{
        first: mark(other),
        second: mark(one),
        same_run: one.run_id == other.run_id,
        from: latest(one.started_at, other.started_at),
        until: earliest(one.finished_at || now, other.finished_at || now)
      }
    end
  end

  # The same second is not an overlap: one attempt ends, and the next one starts.
  defp overlap?(one, other, now) do
    DateTime.before?(one.started_at, other.finished_at || now) and
      DateTime.before?(other.started_at, one.finished_at || now)
  end

  defp mark(row),
    do: Map.take(row, [:id, :run_id, :run, :step, :name, :attempt, :state, :started_at])

  defp latest(one, other), do: if(DateTime.after?(one, other), do: one, else: other)
  defp earliest(one, other), do: if(DateTime.before?(one, other), do: one, else: other)

  @doc """
  The saved Rex location of each attempt of these runs, by the ID of the attempt. An attempt has a
  location only when Koba can confirm that the saved location of its run is of this ticket. The tab and
  the pane are of the attempt, and the computer and the session are of its run.
  """
  def places(runs) do
    confirmed =
      for %{place: "rex"} = run <- runs,
          location = Location.read(run),
          location.state != :unknown,
          into: %{},
          do: {run.id, location}

    if confirmed == %{} do
      %{}
    else
      ids = Map.keys(confirmed)

      Repo.all(
        from a in Attempt,
          where: a.run_id in ^ids and not is_nil(a.window) and not is_nil(a.block),
          select: %{
            id: a.id,
            run_id: a.run_id,
            tab: a.window,
            pane: a.block,
            seen_at: a.watched_at
          }
      )
      |> Map.new(fn row ->
        location = confirmed[row.run_id]

        {row.id,
         %{
           computer: location.computer,
           server: location.server,
           session: location.session,
           tab: row.tab,
           pane: row.pane,
           seen_at: row.seen_at
         }}
      end)
    end
  end

  @doc """
  Where a file of the evidence is. `:private` is a file that only this Koba serves from the workspace.
  `:outside` is a link to another system, and Koba does not fetch it. Other items give nil.
  """
  def visibility(%{media: index}) when is_integer(index), do: :private

  def visibility(%{kind: kind, href: "https://" <> _}) when kind in ~w(screenshot demo),
    do: :outside

  def visibility(_item), do: nil

  @doc "The text of `visibility/1`. Koba keeps no record that a tracker got a copy, and it says so."
  def visibility_text(:private),
    do: "Private media. It stays in this workspace. Koba has no record that a tracker got a copy."

  def visibility_text(:outside), do: "Copy outside of Koba. Koba does not fetch this link."
  def visibility_text(nil), do: nil
end
