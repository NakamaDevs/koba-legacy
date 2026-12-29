defmodule Koba.Upkeep.Run do
  @moduledoc """
  Makes the accepted changes of a preview, one item after the other, and takes them back. Before each change, it
  reads the item again. See decisions 22 to 28 of `docs/specs/k44-keep-the-board-current.md`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Config, Repo, Tasks, Upkeep, Workspace}
  alias Koba.Tasks.Trace
  alias Koba.Upkeep.{Preview, Row, Source, Writer}

  @not_there "GitHub accepted the change, but the value is not there yet"

  @doc "Makes each accepted row that is not changed."
  def run(run, task, preview) do
    work(run, task, preview, "run", fn context ->
      rows = Enum.reject(preview.rows, &(&1.state in ["changed", "left_out"]))

      rows =
        for row <- rows,
            do: if(row.state == "working", do: row, else: save(row, state: "accepted", note: nil))

      rows
      |> Enum.chunk_by(& &1.item["id"])
      |> each(fn rows ->
        id = hd(rows).item["id"]
        done = Enum.filter(preview.rows, &(&1.state == "changed" and &1.item["id"] == id))
        item(rows, done, context)
      end)
    end)
  end

  @doc "Gives each changed row its value of before, the last one first."
  def back(run, task, preview) do
    work(run, task, preview, "back", fn context ->
      preview.rows
      |> Enum.filter(&Upkeep.back_row?/1)
      |> Enum.reverse()
      |> each(&back_row(&1, preview, context))
    end)
  end

  defp work(run, task, preview, step, work) do
    Trace.attach(run)
    repository = task["repository"]
    run = Tasks.step(run, step, "running")

    result =
      Trace.span("board", if(step == "run", do: "Change GitHub", else: "Take back"), fn _ ->
        # The IDs can be new since the preview.
        case Source.names(repository, preview.rules) do
          {:ok, names} ->
            statuses = Config.statuses(Workspace.config(), repository)
            {work.(%{names: names, board: names.board["id"], statuses: statuses}), []}

          {:error, text} ->
            {{:stop, text}, []}
        end
      end)

    {state, error} = if result == :ok, do: {"done", nil}, else: {"stopped", elem(result, 1)}

    changes =
      if step == "run", do: [state: state, error: error], else: [back: state, error: error]

    Repo.update_all(from(p in Preview, where: p.id == ^preview.id), set: changes)
    text = report(preview.id, step)
    Tasks.step(run, step, if(error, do: "failed", else: "done"), text)
    Tasks.close(run.id, if(error, do: "failed", else: "done"), error)
  end

  defp report(id, step) do
    field = if step == "run", do: :state, else: :back
    rows = Repo.all(from r in Row, where: r.preview_id == ^id, select: field(r, ^field))

    rows
    |> Enum.reject(&(&1 in [nil, "left_out"]))
    |> Enum.frequencies()
    |> Enum.map_join(", ", fn {k, n} -> "#{n} #{k}" end)
  end

  # Goes on until something says stop.
  defp each(all, work) do
    Enum.reduce_while(all, :ok, fn one, :ok ->
      case work.(one) do
        :ok -> {:cont, :ok}
        stop -> {:halt, stop}
      end
    end)
  end

  ## The changes of one item

  defp item(rows, done, context) do
    case Source.item(hd(rows).item["id"], context.board) do
      {:ok, fresh} ->
        # After a lost answer, the value can be there already.
        rows =
          for row <- rows do
            cond do
              row.state != "working" -> row
              holds?(fresh, row, row.chosen) -> save(row, state: "changed", note: nil)
              true -> save(row, state: "accepted", note: nil)
            end
          end

        {new, rows} = Enum.split_with(rows, &(&1.state == "changed"))
        done = done ++ new
        expected = Enum.reduce(done, hd(done ++ rows).item, &put/2)
        rows(rows, done, expected, fresh, context)

      {:refused, text} ->
        # GitHub can have the value of a row that is still `working`.
        for row <- rows do
          state = if row.state == "working", do: "working", else: "failed"
          save(row, state: state, note: text)
        end

        :ok

      {_, text} ->
        {:stop, text}
    end
  end

  defp rows([], _done, _expected, _fresh, _context), do: :ok

  defp rows([row | rest] = rows, done, expected, fresh, context) do
    case differences(expected, fresh, Enum.any?(done ++ rows, &(&1.rule == "stale"))) do
      [] ->
        if row.needs && not Enum.any?(done, &(&1.key == row.needs)) do
          save(row,
            state: "skipped",
            note: "It needs the change of the #{row.needs}, which did not occur"
          )

          rows(rest, done, expected, fresh, context)
        else
          write(row, rest, done, expected, fresh, context)
        end

      different ->
        note = "Changed after the preview: #{Enum.join(different, ", ")}"
        for row <- rows, do: save(row, state: "skipped", note: note)
        :ok
    end
  end

  defp write(row, rest, done, expected, fresh, context) do
    row = save(row, state: "working", note: nil)

    with :ok <- set(fresh, row, row.before, row.chosen, context),
         {:ok, new} <- read_after(fresh, context) do
      if holds?(new, row, row.chosen) do
        row = save(row, state: "changed")

        if new["open"],
          do: rows(rest, [row | done], put(row, expected), new, context),
          else: closed(new)
      else
        save(row, note: @not_there)
        if new["open"], do: :ok, else: closed(new)
      end
    else
      # The other rows of this item wait too, because Koba does not know what the item has now.
      {:unknown, text} ->
        save(row, note: text)
        :ok

      {:refused, text} ->
        save(row, state: "failed", note: text)
        rows(rest, done, expected, fresh, context)

      {:stop, text} ->
        # GitHub can refuse the read after a good change, so the next try reads first.
        save(row, note: text)
        {:stop, text}

      {:lost, text} ->
        save(row, note: "The answer did not arrive, so Koba does not know if GitHub changed it")
        {:stop, text}
    end
  end

  # GitHub accepted the change, so a refused read does not mean that the change failed.
  defp read_after(item, context) do
    with {:refused, text} <- Source.item(item["id"], context.board),
         do: {:unknown, "GitHub accepted the change, but Koba could not read the item: #{text}"}
  end

  defp closed(item),
    do: {:stop, "##{item["number"]} is closed after a change of Koba. Koba did not ask for this"}

  defp set(item, row, from, to, context) do
    # GitHub asks for one second between two changes.
    Process.sleep(Application.get_env(:koba, :upkeep_pause, 1_000))
    Writer.set(item, row.field, from, to, context.names, context.statuses)
  end

  ## The way back of one row

  defp back_row(row, preview, context) do
    case Source.item(row.item["id"], context.board) do
      {:ok, fresh} ->
        cond do
          holds?(fresh, row, row.before) and (row.back == "working" or row.state == "changed") ->
            returned(row, preview)

          not holds?(fresh, row, row.chosen) and row.state == "working" ->
            stays(row, "Koba did not change it")

          not holds?(fresh, row, row.chosen) ->
            stays(row, "Changed after Koba: #{now(fresh, row)}")

          not fresh["open"] ->
            stays(row, "The item is closed now")

          true ->
            give_back(row, preview, fresh, context)
        end

      {:refused, text} ->
        # GitHub can have the value of before already.
        back = if row.back == "working", do: "working", else: "failed"
        save(row, back: back, back_note: text)
        :ok

      {_, text} ->
        {:stop, text}
    end
  end

  defp give_back(row, preview, fresh, context) do
    row = save(row, back: "working", back_note: nil)
    # Only the copy has the accounts of before.
    item =
      if row.field == "assignee", do: %{fresh | "assignees" => row.item["assignees"]}, else: fresh

    with :ok <- set(item, row, row.chosen, row.before, context),
         {:ok, new} <- read_after(fresh, context) do
      if holds?(new, row, row.before),
        do: returned(row, preview),
        else: save(row, back_note: @not_there)

      if new["open"], do: :ok, else: closed(new)
    else
      {:unknown, text} ->
        save(row, back_note: text)
        :ok

      {:refused, text} ->
        save(row, back: "failed", back_note: text)
        :ok

      {_, text} ->
        save(row, back_note: text)
        {:stop, text}
    end
  end

  # Without this, the next preview proposes the same change again.
  defp returned(row, preview) do
    save(row, back: "back", back_note: nil)
    Upkeep.keep_out(preview, row, row.chosen)
    :ok
  end

  defp stays(row, note) do
    save(row, back: "stays", back_note: note)
    :ok
  end

  ## Values

  defp holds?(item, %{field: "label", chosen: [name]}, value),
    do: Source.label?(item, name) == (value != [])

  defp holds?(item, row, value), do: Source.value(item, row.field) == Enum.sort(value)

  # The copy with the change of this row.
  defp put(%{field: "label", chosen: [name]}, item), do: Map.update!(item, "labels", &[name | &1])
  defp put(%{field: "assignee"}, item), do: %{item | "assignees" => []}
  defp put(row, item), do: Map.put(item, row.field, List.first(row.chosen))

  defp now(item, %{field: "label", chosen: [name]}),
    do: "the label #{name} is #{if(Source.label?(item, name), do: "there", else: "gone")}"

  defp now(item, row), do: "the #{row.field} is #{text(Source.value(item, row.field))} now"

  # What a person changed after the preview, in words.
  defp differences(expected, fresh, comments?) do
    copy = Source.copy(fresh)

    Enum.reject(
      [
        !fresh["open"] && "it is closed now",
        expected["title"] != copy["title"] && "the title is “#{copy["title"]}” now",
        expected["text"] != copy["text"] && "the text",
        labels(expected) != labels(copy) && "the labels are #{text(copy["labels"])} now",
        expected["milestone"] != copy["milestone"] && now(copy, %{field: "milestone"}),
        Source.value(expected, "assignee") != Source.value(copy, "assignee") &&
          now(copy, %{field: "assignee"}),
        expected["status"] != copy["status"] && now(copy, %{field: "status"}),
        (comments? and expected["commented_at"] != copy["commented_at"]) &&
          "there is a new comment"
      ],
      &(!&1)
    )
  end

  defp labels(item),
    do: item["labels"] |> Enum.map(&String.downcase/1) |> Enum.uniq() |> Enum.sort()

  defp text([]), do: "empty"
  defp text(values), do: Enum.join(values, ", ")

  defp save(row, changes) do
    row = row |> Ecto.Changeset.change(changes) |> Repo.update!()
    Tasks.broadcast(:step)
    row
  end
end
