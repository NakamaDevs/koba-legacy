defmodule Koba.Releases do
  @moduledoc """
  The release tasks of the queue: their data, their lock, and what a page and an action do with them.
  `Koba.Releases.Server` does the parts. See `docs/specs/k86-release-in-the-queue.md`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Repo, Work}
  alias Koba.Releases.{Commands, Setting, Task}
  alias Koba.Work.{Attempt, Attempts, Heavy, Queue, QueueLine, Run}

  # One number for all processes that ask PostgreSQL for the lock of a repository.
  @lock 1_050_086
  # A push of a person can be first so many times.
  @starts 2
  # The steps of a ticket that push the default branch, or release it.
  @steps [12, 16]
  @busy "The release works now, so it ends by itself. You can remove it when it waits or failed"

  ## What the owner does

  @doc "Adds a release of a repository at the end of today, this week, or later."
  def add(repository, form \\ %{}, automatic? \\ false) do
    with {:ok, _commands} <- Commands.read(repository) do
      fn ->
        line = %QueueLine{
          repository: repository,
          number: "release",
          kind: "release",
          title: "Release",
          due: form["due"]
        }

        with {:ok, line} <- Queue.insert(line, "A release of this repository already waits") do
          Repo.insert!(%Task{
            line_id: line.id,
            repository: repository,
            automatic: automatic?,
            added_at: DateTime.utc_now()
          })

          line
        else
          {:error, text} -> Repo.rollback(text)
        end
      end
      |> Repo.transaction()
      |> changed()
    end
  end

  @doc "Goes on with the part that failed. Before the push, the server can make it start with Version."
  def again(id) do
    changing(id, fn
      %{state: "failed"} = task, line ->
        part = Task.next(task)
        # Without this, the page would show the failure of the last time.
        parts =
          Map.update!(task.parts, part, &Map.merge(&1, %{"state" => "waits", "text" => nil}))

        update(line, ended_at: nil)
        update(task, state: "works", parts: parts, starts: 0, message: nil, finished_at: nil)

      _task, _line ->
        Repo.rollback("This release did not fail")
    end)
  end

  @doc "Takes a release out of the queue that waits or failed. What is public stays public."
  def remove(id) do
    changing(id, fn
      %{state: "waits"} = task, line ->
        Repo.delete!(line)
        close(task, "removed")

      %{state: "failed"} = task, line ->
        update(line, ended_at: DateTime.utc_now())
        close(task, "removed")

      _task, _line ->
        Repo.rollback(@busy)
    end)
  end

  defp changing(id, work) do
    fn ->
      lock()
      line = Repo.one(from(l in QueueLine, where: l.id == ^id, lock: "FOR UPDATE"))
      task = line && of_line(line)
      if task, do: work.(task, line), else: Repo.rollback("Koba does not know this release")
    end
    |> Repo.transaction()
    |> changed()
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp of_line(line), do: Repo.one(from(t in Task, where: t.line_id == ^line.id))

  # The automatic mode does not add the same work again.
  defp close(task, state) do
    update(task,
      state: state,
      holds: false,
      queued_at: nil,
      finished_at: DateTime.utc_now(),
      failed_commit: task.failed_commit || known(task.repository)
    )
  end

  defp known(repository) do
    with {:ok, folder, ref} <- Commands.branch(repository),
         do: Commands.commit(folder, ref),
         else: (_ -> nil)
  end

  defp changed({:ok, _} = result) do
    Work.broadcast()
    result
  end

  defp changed(error), do: error

  ## What the queue and the pages read

  def get(id), do: Repo.get(Task, id)

  @doc "The newest release tasks of all repositories, for the page Releases."
  def recent(limit \\ 20),
    do: Repo.all(from(t in Task, order_by: [desc: t.added_at], limit: ^limit))

  @doc "The setting of each repository that has one, by its name in small letters."
  def settings, do: Map.new(Repo.all(Setting), &{&1.repository, &1})

  @doc "The tasks of these lines, by the ID of the line."
  def of(lines) do
    ids = for %{kind: "release"} = line <- lines, do: line.id

    if ids == [],
      do: %{},
      else: Map.new(Repo.all(from(t in Task, where: t.line_id in ^ids)), &{&1.line_id, &1})
  end

  @doc "The tasks that work, in the order of their start."
  def working,
    do: Repo.all(from(t in Task, where: t.state == "works", order_by: t.started_at))

  @doc "The Checks and Builds that have a place of this computer, as `Koba.Work.Heavy` counts them."
  def heavy,
    do: for({task, part, "works"} <- heavy_parts(), do: {Task.run(task), Task.title(part)})

  @doc "The Checks and Builds that wait for a place."
  def heavy_waiting,
    do: for({%{queued_at: %{}} = task, _, "waits"} <- heavy_parts(), do: Task.run(task))

  defp heavy_parts do
    for task <- working(),
        part = Task.next(task),
        Task.heavy?(part),
        do: {task, part, Task.state(task, part)}
  end

  @doc "What the page says about a release that is not in the group of the lines that wait."
  def text(%Task{state: "works"} = task) do
    case Task.next(task) do
      nil -> "Koba ends the release"
      part -> task.message || "Works on the part #{Task.title(part)}"
    end
  end

  def text(%Task{state: "done"} = task), do: "Done. #{task.message}"
  def text(%Task{state: "replaced"}), do: "Failed, and a newer release replaced it"
  def text(%Task{state: "removed"}), do: "Failed, and you removed it"
  def text(%Task{message: message}), do: message || ""

  ## One release at a time

  @doc """
  Which repositories cannot start a release now, with the reason, by their name in small letters.
  """
  def busy do
    tasks = Repo.all(from(t in Task, where: t.holds))

    steps =
      Repo.all(
        from(a in Attempt,
          join: r in Run,
          on: r.id == a.run_id,
          where: is_nil(r.finished_at) and is_nil(a.finished_at) and a.step in @steps,
          select: {r, a.step}
        )
      )

    Map.new(steps, fn {run, step} ->
      {String.downcase(run.repository), "Waits for step #{step} of #{Heavy.name(run)}"}
    end)
    |> Map.merge(
      Map.new(
        tasks,
        &{String.downcase(&1.repository), "Waits for the release of #{&1.repository}"}
      )
    )
  end

  # Each function that starts a release, a part, or a step 12 or 16 takes this lock first in its transaction.
  defp lock, do: Repo.query!("select pg_advisory_xact_lock($1)", [@lock])

  @doc "The queue starts this line. Gives if it did, because the owner can remove it at the same moment."
  def start(line) do
    fn ->
      lock()
      line = Repo.one(from(l in QueueLine, where: l.id == ^line.id, lock: "FOR UPDATE"))
      task = line && of_line(line)

      if task && task.state == "waits" && not is_map_key(busy(), String.downcase(task.repository)) do
        replace(task)
        # Now another release can wait, because only one line can have the number `release`.
        update(line, run_id: task.id, number: "release-#{line.id}", problem: nil)
        update(task, state: "works", holds: true, started_at: DateTime.utc_now())
      else
        Repo.rollback(:other)
      end
    end
    |> Repo.transaction()
    |> changed()
    |> elem(0) == :ok
  end

  # The new release has the work of the older ones that failed, and it also changes the local version. Only a
  # release on GitHub that failed is still missing after it.
  defp replace(task) do
    for old <- of_repository(task.repository),
        old.state == "failed",
        Task.next(old) != "publish" do
      Repo.update_all(from(l in QueueLine, where: l.id == ^old.line_id),
        set: [ended_at: DateTime.utc_now()]
      )

      close(old, "replaced")
    end
  end

  @doc """
  Saves that the next part of a task starts, and gives `{:ok, task, part}`. Otherwise `:wait`, and the page says
  for what. `measure` is the one of `Koba.Work.Heavy`.
  """
  def begin(id, measure) do
    {:ok, result} =
      Repo.transaction(fn ->
        lock()

        task =
          Repo.one(from(t in Task, where: t.id == ^id and t.state == "works", lock: "FOR UPDATE"))

        part = task && Task.next(task)
        if part, do: begin(task, part, measure), else: :wait
      end)

    if result != :wait, do: Work.broadcast()
    if match?({:said, _}, result), do: :wait, else: result
  end

  defp begin(task, part, measure) do
    heavy? = Task.heavy?(part)

    reason =
      cond do
        Work.setting().queue == "off" ->
          "Waits, because the queue is paused"

        text = other(task, part) ->
          text

        reason = heavy? && Heavy.refusal(Task.run(task), measure) ->
          Heavy.text(Task.title(part), reason)

        true ->
          nil
      end

    if reason do
      # The place in the order of the heavy steps stays from the first try.
      queued = if heavy?, do: task.queued_at || DateTime.utc_now()
      said? = task.message != reason
      if said? or task.queued_at != queued, do: update(task, message: reason, queued_at: queued)
      if said?, do: {:said, reason}, else: :wait
    else
      old = task.parts[part] || %{}

      new = %{
        "state" => "works",
        "n" => (old["n"] || 0) + 1,
        "started_at" => now(),
        "finished_at" => nil,
        "text" => nil
      }

      parts = Map.put(task.parts, part, new)
      {:ok, update(task, parts: parts, holds: true, queued_at: nil, message: nil), part}
    end
  end

  # After "Try again", another release or a ticket can have the lock.
  defp other(task, "local"), do: release(task)
  defp other(%{holds: true}, _part), do: nil
  defp other(task, _part), do: busy()[String.downcase(task.repository)]

  defp release(%{holds: true}), do: nil

  defp release(task) do
    if Enum.any?(of_repository(task.repository), & &1.holds),
      do: "Waits for the release of #{task.repository}"
  end

  @doc "What the local update says about its wait."
  def waits(task, text) do
    query = from(t in Task, where: t.id == ^task.id and t.state == "works")

    if task.message != text do
      Repo.update_all(query, set: [message: text])
      Work.broadcast()
    end
  end

  @doc "Keeps the session in Rex for the next tabs."
  def session(task, session),
    do: Repo.update_all(from(t in Task, where: t.id == ^task.id), set: [session: session])

  @doc """
  Saves the end of a part. `status` is the one of `priv/work/release.pl`, or `:lost`, and `result` is its file.
  """
  def ended(id, part, n, status, result) do
    fn ->
      lock()

      task =
        Repo.one(from(t in Task, where: t.id == ^id and t.state == "works", lock: "FOR UPDATE"))

      # Two processes can look at the same end.
      if task && match?(%{"state" => "works", "n" => ^n}, task.parts[part]),
        do: task |> facts(result) |> ended(part, status, result["text"]),
        else: Repo.rollback(:known)
    end
    |> Repo.transaction()
    |> changed()
  end

  # What the part Version says. The later parts repeat it.
  defp facts(task, result) do
    changes =
      for key <- ~w(base commands commit version notes)a,
          value = result[to_string(key)],
          do: {key, value}

    update(task, changes)
  end

  defp ended(task, part, 0, text) do
    task = part(task, part, "done", text)

    # Now Koba knows the commands of the repository.
    parts =
      for {name, command} <- [{"build", "build"}, {"local", "update"}],
          part == "version" and task.commands[command] == nil,
          into: task.parts,
          do: {name, %{"state" => "not_needed", "n" => 0}}

    task = update(task, parts: parts)
    if Task.next(task) == nil, do: finish(task, "done", text), else: task
  end

  # A push of a person was first.
  defp ended(%{starts: starts} = task, _part, 12, _text) when starts < @starts do
    # Each part keeps its number, because its folder is there.
    parts = Map.new(task.parts, fn {name, part} -> {name, Map.put(part, "state", "waits")} end)
    update(task, parts: parts, starts: starts + 1, base: nil, commit: nil, version: nil)
  end

  defp ended(task, part, 14, text),
    do: task |> part(part, "done", text) |> finish("nothing", text)

  defp ended(task, part, status, text) do
    text = text || "The program of the part #{Task.title(part)} ended without a result"
    task = part(task, part, "failed", text)
    # "Try again" then starts with the build.
    parts =
      if status == 15, do: put_in(task.parts, ["build", "state"], "failed"), else: task.parts

    pushed? = Task.state(task, "push") == "done"
    commit = if(pushed?, do: task.commit, else: task.base) || known(task.repository)
    time = DateTime.utc_now()
    line(task, failed_at: time)

    update(task,
      state: "failed",
      holds: false,
      parts: parts,
      message: text,
      failed_commit: commit,
      finished_at: time
    )
  end

  defp part(task, name, state, text) do
    part =
      Map.merge(task.parts[name], %{"state" => state, "finished_at" => now(), "text" => text})

    update(task, parts: Map.put(task.parts, name, part))
  end

  defp finish(task, state, text) do
    time = DateTime.utc_now()
    line(task, if(state == "done", do: [done_at: time, ended_at: time], else: [ended_at: time]))
    update(task, state: state, holds: false, message: text, finished_at: time)
  end

  defp line(task, changes),
    do: Repo.update_all(from(l in QueueLine, where: l.id == ^task.line_id), set: changes)

  ## The steps of a ticket

  @doc """
  Why step 12 or 16 of a ticket waits for a release, or nil. Only for the transaction that starts the step.
  """
  def hold(run, step, attempts, kind) when step in @steps and kind in ["program", "claude"] do
    lock()
    tasks = of_repository(run.repository)
    works = Enum.find(tasks, &(&1.holds and not Task.published?(&1)))

    cond do
      step == 16 and with_commit(tasks, run, attempts) != nil -> nil
      works -> {:release, "a release of #{run.repository} works now"}
      step == 16 -> expected(tasks, run, attempts)
      true -> nil
    end
  end

  def hold(_run, _step, _attempts, _kind), do: nil

  @doc "The release that is public and has the work of this ticket, or nil. Step 16 has nothing to do then."
  def released(run, attempts), do: run.repository |> of_repository() |> with_commit(run, attempts)

  defp with_commit(tasks, run, attempts) do
    with "" <> commit <- commit(attempts),
         [_ | _] = public <- Enum.filter(tasks, &Task.published?/1),
         {:ok, folder} <- Work.folder(run.repository) do
      Enum.find(public, &Commands.has?(folder, commit, &1.commit))
    else
      _ -> nil
    end
  end

  # The commit of the default branch that has the ticket. A merge can make another one than the push.
  defp commit(attempts) do
    handoffs = Attempts.handoffs(attempts)
    get_in(handoffs, [13, "commit"]) || get_in(handoffs, [12, "commit"])
  end

  # Another release will have this work, so step 16 makes none.
  defp expected(tasks, run, attempts) do
    waits = Enum.any?(tasks, &(&1.state == "waits"))
    newest = Enum.find(tasks, &(&1.state != "waits"))

    cond do
      commit(attempts) == nil ->
        nil

      waits ->
        {:release, "a release of #{run.repository} is in the queue, and it will have this work"}

      not automatic?(run.repository) ->
        nil

      newest && newest.state == "removed" ->
        nil

      newest && newest.state == "failed" ->
        {:release,
         "the release of #{run.repository} failed. Select \"Try again\" for it, or correct the default branch"}

      unreleased?(run.repository) ->
        {:release,
         "Koba releases #{run.repository} by itself, and this release will have this work"}

      true ->
        nil
    end
  end

  defp unreleased?(repository) do
    case Commands.branch(repository) do
      {:ok, folder, ref} -> Commands.unreleased?(folder, ref)
      _ -> false
    end
  end

  @doc "The newest release tasks of a repository. The newest one is the first one."
  def of_repository(repository) do
    key = String.downcase(repository)

    Repo.all(
      from(t in Task,
        where: fragment("lower(?)", t.repository) == ^key,
        order_by: [desc: t.added_at],
        limit: 20
      )
    )
  end

  ## The automatic mode

  @doc "The repositories that Koba releases by itself, with the reason when it cannot do it now."
  def automatic,
    do: Repo.all(from(s in Setting, where: s.automatic, order_by: s.repository))

  @doc "If Koba releases this repository by itself, and nothing refuses it."
  def automatic?(repository),
    do: match?(%{automatic: true, problem: nil}, Repo.get(Setting, String.downcase(repository)))

  @doc "Only the page turns this on, because it is a permission for all later releases."
  def automatic(repository, false) do
    save(repository, automatic: false, problem: nil)
    Work.broadcast()
    :ok
  end

  def automatic(repository, true) do
    with :ok <- Commands.automatic(repository) do
      save(repository, automatic: true, problem: nil)
      Work.broadcast()
      :ok
    end
  end

  @doc "Says on the page why Koba adds no release now, or that nothing refuses it."
  def problem(%{problem: text}, text), do: :ok

  def problem(setting, text) do
    # The owner can select "Never" at the same moment.
    mine = from(s in Setting, where: s.repository == ^setting.repository and s.automatic)
    Repo.update_all(mine, set: [problem: text])
    Work.broadcast()
  end

  defp save(repository, changes) do
    Repo.insert!(struct!(%Setting{repository: String.downcase(repository)}, changes),
      on_conflict: [set: changes],
      conflict_target: :repository
    )
  end

  defp update(row, changes), do: row |> Ecto.Changeset.change(changes) |> Repo.update!()
  defp now, do: DateTime.utc_now(:second) |> DateTime.to_iso8601()
end
