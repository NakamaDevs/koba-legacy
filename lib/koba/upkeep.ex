defmodule Koba.Upkeep do
  @moduledoc """
  The task that keeps the board of a repository current. See `docs/specs/k44-keep-the-board-current.md`.

  `preview/2` reads GitHub and saves what it proposes. Only a click of the owner on the page calls `accept/3`,
  `rest/2`, `take_back/2`, and `accept_rules/3`. The API, MCP, the command, and the schedule never do.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Config, Repo, ServerMode, Tasks, Workspace}
  alias Koba.Tasks.{Server, Trace, Watch}

  alias Koba.Upkeep.{
    Chooser,
    Draft,
    Facts,
    LeftOut,
    OwnRules,
    Preview,
    Proposal,
    Row,
    Rules,
    Run,
    Source
  }

  @busy "Koba works on this board now. Try again when it is ready."
  @changed "The preview changed. This is the new one."

  ## What the page shows

  @doc "The newest preview of a repository with its rows, or nil."
  def current(repository) do
    Repo.one(
      from p in Preview,
        where: p.repository == ^key(repository),
        order_by: [desc: p.id],
        limit: 1,
        preload: :rows
    )
  end

  @doc "The last runs that the owner accepted, with their rows."
  def runs(repository, limit \\ 20) do
    Repo.all(
      from p in Preview,
        where:
          p.repository == ^key(repository) and
            p.state in ["running", "done", "stopped", "interrupted"],
        order_by: [desc: p.id],
        limit: ^limit,
        preload: :rows
    )
  end

  @doc "The job that works on the board now, also for an earlier run, or the newest one, or nil."
  def job(repository) do
    id = task_id(repository)

    Repo.one(
      from r in Tasks.Run,
        where: r.task_id == ^id,
        order_by: [desc: r.state == "running", desc: r.id],
        limit: 1
    )
  end

  def left_out(repository) do
    Repo.all(
      from l in LeftOut,
        where: l.repository == ^key(repository),
        order_by: [l.number, l.key, l.id]
    )
  end

  @doc "The draft and the accepted rules of a repository without a file, or nil."
  def own_rules(repository), do: Repo.get_by(OwnRules, repository: key(repository))

  @doc "The values that the owner can select for a row."
  def values(_preview, %{field: "assignee"}), do: []

  def values(preview, row) do
    known = preview.options[row.field] || []

    known =
      with "label:" <> number <- row.key do
        group = Enum.at(preview.rules["labels"], String.to_integer(number) - 1)["one_of"]
        Enum.filter(known, fn name -> Enum.any?(group, &Rules.same?(&1, name)) end)
      else
        _ -> known
      end

    known -- row.before
  end

  @doc "The rows that GitHub does not have yet, after a run that ended."
  def rest?(preview) do
    preview.state in ["done", "stopped", "interrupted"] and preview.back == nil and
      Enum.any?(preview.rows, &(&1.state in ["accepted", "working", "failed"]))
  end

  def back?(preview) do
    preview.state in ["done", "stopped", "interrupted"] and preview.back != "running" and
      Enum.any?(preview.rows, &back_row?/1)
  end

  @doc false
  def back_row?(row),
    do: row.state in ["changed", "working"] and row.back in [nil, "working", "failed"]

  @doc "Makes a new preview, after a click of the owner."
  def start(repository),
    do: with(:ok <- ready(repository), do: Tasks.start(task(repository)))

  ## The preview

  @doc "Does the steps `read` and `preview` of a run. It never changes GitHub."
  def preview(run, task) do
    Trace.attach(run)
    repository = task["repository"]
    run = Tasks.step(run, "read", "running")

    with {:ok, rules} <- rules(repository),
         {:ok, source} <- read(repository, rules) do
      run = Tasks.step(run, "read", "done", "#{length(source.items)} open items")
      run = Tasks.step(run, "preview", "running")
      rows = propose(run, task, rules, source)
      Tasks.step(run, "preview", "done", count(length(rows), "change"))
      Tasks.close(run.id, "done")
    else
      :none -> draft(run, task)
      {:error, text} -> failed(run, "read", text)
    end
  end

  defp failed(run, step, text) do
    Tasks.step(run, step, "failed", text)
    Tasks.close(run.id, "failed", text)
  end

  defp read(repository, rules) do
    Trace.span("read", "Read the board from GitHub", fn _ ->
      case Source.all(repository, rules) do
        {:error, text} = error -> {error, state: "failed", log: text}
        good -> {good, []}
      end
    end)
  end

  # When the file exists, only the file counts.
  defp rules(repository) do
    statuses = Config.statuses(Workspace.config(), repository)

    found = Source.file(repository, Rules.file_name())
    with {:ok, text} <- found, do: file_found(repository, text != nil)

    case found do
      {:ok, nil} ->
        case own_rules(repository) do
          %{rules: %{} = rules} -> rules |> Rules.encode() |> Rules.parse(statuses)
          _ -> :none
        end

      {:ok, text} ->
        Rules.parse(text, statuses)

      error ->
        error
    end
  end

  defp file_found(repository, found?) do
    Repo.update_all(from(o in OwnRules, where: o.repository == ^key(repository)),
      set: [file_found: found?]
    )
  end

  # A draft that is there stays, because the owner can have changed it.
  defp draft(run, task) do
    repository = task["repository"]
    run = Tasks.step(run, "read", "done", "There is no #{Rules.file_name()}")

    if own_rules(repository) do
      Tasks.step(run, "preview", "skipped", "The draft of the rules waits for you")
      Tasks.close(run.id, "done")
    else
      run = Tasks.step(run, "preview", "running", "Koba writes a draft of the rules")

      case Draft.write(repository, task["model"]) do
        {:ok, text} ->
          save_rules(repository, draft: text)
          Tasks.step(run, "preview", "done", "The draft of the rules waits for you")
          Tasks.close(run.id, "done")

        {:error, text} ->
          failed(run, "preview", text)
      end
    end
  end

  defp propose(run, task, rules, source) do
    repository = key(task["repository"])
    digest = Rules.digest(rules)
    old = Map.new(left_out(repository), &{{&1.item_id, &1.key, &1.digest, &1.value}, &1.id})
    old_id = &old[{&1.item["id"], &1.key, left_out_digest(digest, &1), &1.before}]
    facts = Facts.new(source, rules)
    proposal = Proposal.new(source, rules, facts, DateTime.utc_now(), &(old_id.(&1) != nil))
    answers = Chooser.ask(proposal.rows, task["repository"], task["model"])
    rows = Proposal.answered(proposal.rows, answers, source)

    # The others are about an old value or about old rules.
    kept = Enum.map(proposal.left_out, old_id)

    {:ok, _} =
      Repo.transaction(fn ->
        Repo.delete_all(
          from l in LeftOut, where: l.repository == ^repository and l.id not in ^kept
        )

        Repo.update_all(
          from(p in Preview, where: p.repository == ^repository and p.state == "open"),
          set: [state: "replaced"]
        )

        preview =
          Repo.insert!(%Preview{
            repository: repository,
            task_run_id: run.id,
            state: if(rows == [], do: "empty", else: "open"),
            rules: rules,
            digest: digest,
            counts: Proposal.counts(source),
            options: options(source, task["repository"]),
            missing: proposal.missing,
            off_board: proposal.off_board,
            created_at: DateTime.utc_now(:second)
          })

        for {row, position} <- Enum.with_index(rows, 1) do
          fields = Map.take(row, ~w(key field before after rule reason sure possible mark needs)a)
          fields = Map.merge(fields, %{preview_id: preview.id, position: position})
          Repo.insert!(struct!(Row, Map.put(fields, :item, Source.copy(row.item))))
        end
      end)

    rows
  end

  defp ref(row), do: {row.item["id"], row.key}

  # The rules, and which change of the field it is. The model can select another value each time, so its value does
  # not count. The reason of a row for the assignee has the status that it is about.
  defp left_out_digest(digest, row) do
    status = if row.field == "assignee", do: row.reason
    Rules.digest([digest, row.rule, row.sure && row.after, status])
  end

  # The owner cannot select a status that means the end.
  defp options(source, repository) do
    statuses = Config.statuses(Workspace.config(), repository)

    Map.new(~w(milestone label status), fn field ->
      values = Proposal.options(source, field)

      {field,
       if(field == "status", do: Enum.reject(values, &Rules.ending?(&1, statuses)), else: values)}
    end)
  end

  ## What the owner decides

  @doc """
  Accepts exactly these rows, as a map from the ID of a row to its value, and starts the run. The other rows go to
  the list "Left out". `from` says where the click came from. A preview that is not open changes nothing.
  """
  def accept(preview_id, values, from) do
    decide(preview_id, fn preview ->
      take(preview, "open", state: "running", error: nil, clicks: click(preview, "Change", from))
      if values == %{}, do: Repo.rollback("Select one change or more.")

      if Map.keys(values) -- Enum.map(preview.rows, & &1.id) != [], do: Repo.rollback(@changed)
      statuses = Config.statuses(Workspace.config(), preview.repository)

      {accepted, others} = Enum.split_with(preview.rows, &is_map_key(values, &1.id))
      keys = for row <- accepted, values[row.id] == value_text(row.after), do: ref(row)

      for row <- accepted do
        value = value!(preview, row, values[row.id], statuses)

        if row.needs && {row.item["id"], row.needs} not in keys,
          do:
            Repo.rollback(
              "##{row.item["number"]}: this change needs the one of its #{row.needs}."
            )

        change(row, state: "accepted", chosen: value)
      end

      leave(preview, others)
      "run"
    end)
  end

  defp value!(_preview, %{possible: false} = row, _value, _statuses),
    do: Repo.rollback("##{row.item["number"]}: GitHub does not have this value.")

  defp value!(_preview, %{field: "assignee"}, _value, _statuses), do: []

  defp value!(preview, row, value, statuses) do
    cond do
      row.field == "status" and Rules.ending?(value, statuses) ->
        Repo.rollback("#{value} means the end of an item, and Koba never sets it.")

      value not in values(preview, row) ->
        Repo.rollback("##{row.item["number"]}: select a value for its #{row.field}.")

      true ->
        [value]
    end
  end

  @doc "The value of a row as the form of the page sends it."
  def value_text(nil), do: ""
  def value_text(value), do: List.first(value) || ""

  @doc "Makes the rows of a run that are not changed."
  def rest(preview_id, from) do
    decide(preview_id, fn preview ->
      if not rest?(preview), do: Repo.rollback("There is nothing left to do.")

      take(preview, preview.state,
        state: "running",
        error: nil,
        clicks: click(preview, "Do the rest", from)
      )

      "run"
    end)
  end

  @doc "Gives each changed row its value of before."
  def take_back(preview_id, from) do
    decide(preview_id, fn preview ->
      if not back?(preview), do: Repo.rollback("There is nothing to take back.")

      take(preview, preview.state,
        back: "running",
        error: nil,
        clicks: click(preview, "Take back", from)
      )

      "back"
    end)
  end

  @doc "Leaves out all rows of a preview. GitHub does not change."
  def leave_out(preview_id, from) do
    decide(preview_id, fn preview ->
      take(preview, "open", state: "left_out", clicks: click(preview, "Leave out all", from))
      leave(preview, preview.rows)
      nil
    end)
  end

  @doc "The next preview can show the rows of this item again."
  def show_again(repository, item_id) do
    with :ok <- ready(repository) do
      Repo.delete_all(
        from l in LeftOut, where: l.repository == ^key(repository) and l.item_id == ^item_id
      )

      Tasks.broadcast(:board)
      :ok
    end
  end

  @doc "The rules of a repository without a file, as the owner wrote or accepted them."
  def accept_rules(repository, text, from) do
    statuses = Config.statuses(Workspace.config(), repository)

    with :ok <- ready(repository),
         :ok <- no_file(repository),
         {:ok, rules} <- Rules.parse(text, statuses) do
      now = DateTime.utc_now(:second)

      save_rules(repository,
        rules: rules,
        draft: Rules.encode(rules),
        accepted_at: now,
        accepted_from: from
      )

      Tasks.broadcast(:board)
      :ok
    end
  end

  defp no_file(repository) do
    if match?(%{file_found: true}, own_rules(repository)),
      do: {:error, "The repository has #{Rules.file_name()} now, so only the file counts."},
      else: :ok
  end

  defp save_rules(repository, changes) do
    (own_rules(repository) || %OwnRules{repository: key(repository)})
    |> Ecto.Changeset.change(changes)
    |> Repo.insert_or_update!()
  end

  # `work` gives the step of the task that must start now, or nil.
  defp decide(preview_id, work) do
    with %Preview{} = preview <- Repo.get(Preview, preview_id) || {:error, @changed},
         :ok <- ready(preview.repository),
         {:ok, step} <- Repo.transaction(fn -> preview |> Repo.preload(:rows) |> work.() end) do
      # The warning is about the preview that waits. An earlier run says nothing about it.
      if preview.state == "open", do: Watch.close_preview(task_id(preview.repository))
      Tasks.broadcast(:board)
      if step, do: start(preview, step), else: :ok
    end
  end

  # If Koba cannot start the work, the page has "Do the rest" for it.
  defp start(preview, step) do
    task = task(preview.repository)

    case Server.start_step(task, %{id: preview.task_run_id}, step, []) do
      {:ok, _} ->
        :ok

      {:error, _} = error ->
        close_run(preview.task_run_id, "stopped")
        error
    end
  end

  defp ready(repository) do
    cond do
      ServerMode.on?() -> {:error, ServerMode.text()}
      task(repository) == nil -> {:error, "The task for this board is no longer in koba.json."}
      busy?(repository) -> {:error, @busy}
      true -> :ok
    end
  end

  @doc "If Koba reads or changes this board now, or if a job waits for it."
  def busy?(repository) do
    id = task_id(repository)

    # The queue comes first. A job leaves the queue only after its run is open, so a job that starts between the
    # two looks is in one of them. In the other order, both looks could miss it.
    Enum.any?(Tasks.queue(), &(&1.task["id"] == id)) or
      Repo.exists?(from r in Tasks.Run, where: r.task_id == ^id and r.state == "running")
  end

  # Two clicks at the same time: only one of them finds the old state.
  defp take(preview, state, changes) do
    query =
      from p in Preview,
        where: p.id == ^preview.id and p.state == ^state and p.clicks == ^preview.clicks

    case Repo.update_all(query, set: changes) do
      {1, _} -> :ok
      _ -> Repo.rollback(@changed)
    end
  end

  defp click(preview, what, from) do
    now = DateTime.to_iso8601(DateTime.utc_now(:second))
    preview.clicks ++ [%{"what" => what, "at" => now, "from" => from}]
  end

  # A value that GitHub does not have must come back as soon as GitHub has it, together with each row that needs it.
  # The owner could not select these rows, so they are not a decision.
  defp leave(preview, rows) do
    impossible = for row <- preview.rows, not row.possible, do: ref(row)

    for row <- rows do
      if row.possible and {row.item["id"], row.needs} not in impossible,
        do: keep_out(preview, row, row.after)

      change(row, state: "left_out")
    end
  end

  @doc false
  def keep_out(preview, row, value) do
    Repo.insert!(
      %LeftOut{
        repository: preview.repository,
        item_id: row.item["id"],
        key: row.key,
        field: row.field,
        value: row.before,
        after: value,
        digest: left_out_digest(preview.digest, row),
        number: row.item["number"],
        title: row.item["title"],
        url: row.item["url"]
      },
      on_conflict: {:replace, [:value, :after, :title]},
      conflict_target: [:repository, :item_id, :key, :digest]
    )
  end

  defp change(row, changes), do: row |> Ecto.Changeset.change(changes) |> Repo.update!()

  ## The run

  @doc "Does the step `run` or `back` for `Koba.Tasks.Server`, after a click of the owner."
  def step(run, task, key, _items) when key in ["run", "back"] do
    preview = Repo.one!(from p in Preview, where: p.task_run_id == ^run.id, preload: :rows)
    if key == "run", do: Run.run(run, task, preview), else: Run.back(run, task, preview)
  end

  @doc "A run that ended before its last row. `rest/2` and `take_back/2` can go on."
  def close_run(task_run_id, state),
    do: close(from(p in Preview, where: p.task_run_id == ^task_run_id), state)

  @doc "Koba started again, so nothing works now."
  def interrupt, do: close(Preview, "interrupted")

  defp close(query, state) do
    state = if state == "interrupted", do: state, else: "stopped"

    text =
      if state == "interrupted", do: "Koba started again in the middle", else: "The run stopped"

    Repo.update_all(from(p in query, where: p.state == "running"),
      set: [state: state, error: text]
    )

    Repo.update_all(from(p in query, where: p.back == "running"), set: [back: state, error: text])
    :ok
  end

  ## Names

  # Names of GitHub compare without case.
  defp key(repository), do: String.downcase(repository)

  @doc "The task of a repository from `koba.json`, or nil."
  def task(repository) do
    Enum.find(Tasks.boards(), &(key(&1["repository"]) == key(repository)))
  end

  def task_id(repository), do: (task(repository) || %{"id" => "board:" <> repository})["id"]

  @doc "The repository of the ID of a task, or nil when the task is not about a board."
  def repository("board:" <> repository), do: repository
  def repository(_id), do: nil

  defp count(0, _word), do: "Nothing to change"
  defp count(1, word), do: "1 #{word}"
  defp count(number, word), do: "#{number} #{word}s"
end
