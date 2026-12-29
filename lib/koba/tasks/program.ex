defmodule Koba.Tasks.Program do
  @moduledoc """
  A task that is a program of Koba, and not a review of projects: for example a task of the owner, the review of
  the runs, the triage, or the updates of Dependabot. `Koba.Tasks.programs/0` has the list of their modules.

  A module has `tasks/0`, which gives its tasks as maps with "id", "name", "about", "kind", "steps" as
  `{key, name}`, and "schedule" or "minutes". It has `run/2`, which gets the run and the task, and gives `:ok`,
  `{:ok, text}`, or `{:error, text}`. It can have `step/4` for a step by hand, and `code/2` for the page.
  """

  alias Koba.{Repo, Tasks}
  alias Koba.Tasks.{Run, Trace}

  @doc "Does the run of a task, and closes it."
  def run(run, %{"program" => module} = task) do
    Trace.attach(run)
    finish(run, module.run(run, task))
  end

  @doc "Does one step by hand in a run that ended, when the module has one."
  def step(run, %{"program" => module} = task, key, items) do
    Trace.attach(run)

    if function_exported?(module, :step, 4),
      do: finish(run, module.step(run, task, key, items)),
      else: Tasks.close(run.id, "failed", "This task has no step by hand")
  end

  defp finish(run, {:error, text}), do: Tasks.close(run.id, "failed", Tasks.message(text))
  defp finish(run, _result), do: Tasks.close(run.id, "done")

  @doc """
  Does one step of the run, with its state on the page and its piece in the trace. The work gives `:ok`,
  `{:ok, text}`, `{:ok, text, value}`, `{:skip, text}`, or `{:error, text}`. This gives the same value back.
  """
  def step(run, key, work) do
    name = Tasks.step_name_of(run.task_id, key)
    mark(run, key, "running", nil)

    result =
      Trace.span("step", name, fn log ->
        case work.(log) do
          {:error, text} = error -> {error, state: "failed", log: Tasks.message(text)}
          other -> {other, []}
        end
      end)

    case result do
      {:error, text} -> mark(run, key, "failed", Tasks.message(text))
      {:skip, text} -> mark(run, key, "skipped", text)
      {:ok, text} when is_binary(text) -> mark(run, key, "done", text)
      {:ok, text, _value} -> mark(run, key, "done", text)
      _ -> mark(run, key, "done", nil)
    end

    result
  end

  @doc "Marks the steps that did not start, so that the page does not show that they wait."
  def skip(run, keys, text) do
    for key <- keys, do: mark(run, key, "skipped", text)
    :ok
  end

  # Another step can have changed the run, so this reads it again.
  defp mark(run, key, state, text),
    do: Run |> Repo.get!(run.id) |> Tasks.step(key, state, text && String.slice(text, 0, 500))

  @doc "Keeps what the run made, for the page and for the API. The new keys replace the old ones."
  def keep(run, result) do
    run = Repo.get!(Run, run.id)

    run
    |> Ecto.Changeset.change(result: Map.merge(run.result || %{}, result))
    |> Repo.update!()

    Tasks.broadcast(:step)
    :ok
  end

  @doc "The newest run of a task that kept a result, or nil."
  def last_result(task_id) do
    import Ecto.Query, only: [from: 2]

    Repo.one(
      from r in Run,
        where: r.task_id == ^task_id and not is_nil(r.result),
        order_by: [desc: r.id],
        limit: 1
    )
  end
end
