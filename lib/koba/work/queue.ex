defmodule Koba.Work.Queue do
  @moduledoc """
  The queue of tickets and releases: their order, what starts next, and why the others wait. Only
  `Koba.Work.QueueServer` calls `look/0`, so nothing starts two times. See `docs/specs/k54-queue-of-tickets.md`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Board, Releases, Repo, Work}
  alias Koba.Tasks.Schedule
  alias Koba.Work.{Attempt, Attempts, Capacity, Heavy, Question, Questions, QueueLine, Run}

  @failures 3
  # From this step on, a ticket changes files. Step 20 only looks at the result.
  @changes 6..19
  @due ~w(today week later)
  # One number for all processes that ask PostgreSQL if a ticket can change its files.
  @lock 1_050_054

  def places, do: capacity(Work.setting()).target
  def failures, do: @failures

  ## What the owner does

  @doc """
  Adds a ticket of `Koba.Board` at the end. `form` has the fields of the form that starts an agent, and also
  `due` and `after`.
  """
  def add(ticket, form) do
    number = to_string(ticket.number)
    options = Map.take(form, ~w(place server kind step text workspace))

    with {:ok, other} <- after_number(form["after"]),
         :ok <- no_circle(ticket.repository, number, other),
         nil <- Work.of(Work.active(), ticket) do
      %QueueLine{
        repository: ticket.repository,
        number: number,
        title: ticket.title,
        due: form["due"],
        after: other,
        options: options,
        workspace_id: workspace_id(ticket, options)
      }
      |> insert("This ticket is already in the queue")
      |> tap(fn result -> if match?({:ok, _}, result), do: Work.broadcast() end)
    else
      %Run{} -> {:error, "An agent already works on this ticket"}
      error -> error
    end
  end

  # The workspace of the ticket when it came into the queue, or nil when Koba cannot say it now.
  defp workspace_id(ticket, options) do
    case options["workspace"] || Work.preview(ticket, options) do
      %{"workspace_id" => id} -> id
      {:ok, %{"workspace_id" => id}} -> id
      _ -> nil
    end
  end

  @doc "Saves a new line at the end. `error` is the text when the queue already has it."
  def insert(line, error) do
    %{
      line
      | due: if(line.due in @due, do: line.due, else: "today"),
        position: (Repo.aggregate(QueueLine, :max, :position) || 0) + 1,
        added_at: DateTime.utc_now()
    }
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint(:number, name: :work_queue_open)
    |> Repo.insert()
    |> case do
      {:ok, line} -> {:ok, line}
      {:error, _} -> {:error, error}
    end
  end

  defp after_number(text) do
    case String.trim(text || "") |> String.trim_leading("#") |> String.upcase() do
      "" ->
        {:ok, nil}

      number ->
        if number =~ ~r/\A([A-Z][A-Z0-9_]*-)?[1-9]\d{0,8}\z/,
          do: {:ok, number},
          else: {:error, "Write the number of one ticket of this repository, such as 12"}
    end
  end

  defp no_circle(_repository, _number, nil), do: :ok
  defp no_circle(_repository, number, number), do: {:error, "A ticket cannot wait for itself"}

  defp no_circle(repository, number, other) do
    lines =
      for line <- open(), same?(line.repository, repository), into: %{}, do: {line.number, line}

    if number in chain(lines, other, []),
      do:
        {:error, "Ticket #{other} already waits for this one, so both would wait without an end"},
      else: :ok
  end

  defp chain(_lines, nil, seen), do: seen

  defp chain(lines, number, seen) do
    if number in seen,
      do: seen,
      else: chain(lines, lines[number] && lines[number].after, [number | seen])
  end

  @doc "Moves a line that waits: `:up` or `:down` by one, or `:next` to the first place of today."
  def move(id, how) do
    change(id, fn line, waiting ->
      group = Enum.filter(waiting, &(&1.due == line.due))
      index = Enum.find_index(group, &(&1.id == line.id))

      case how do
        :next ->
          update(line, due: "today", problem: nil)
          in_order([line | List.delete(waiting, line)])

        :up when index > 0 ->
          swap(line, Enum.at(group, index - 1))

        :down when index < length(group) - 1 ->
          swap(line, Enum.at(group, index + 1))

        _ ->
          :ok
      end
    end)
  end

  defp swap(one, other) do
    update(one, position: other.position)
    update(other, position: one.position)
  end

  defp in_order(lines) do
    for {line, position} <- Enum.with_index(lines, 1), do: update(line, position: position)
  end

  @doc "Changes when a line is due. It is then the last one of its group."
  def due(id, due) when due in @due do
    change(id, fn line, waiting ->
      last = waiting |> Enum.map(& &1.position) |> Enum.max()
      if line.due != due, do: update(line, due: due, position: last + 1)
    end)
  end

  def due(_id, _due), do: {:error, "Select today, this week, or later"}

  @doc "Removes the text of a ticket that could not start."
  def again(id), do: change(id, fn line, _ -> update(line, problem: nil) end)

  @doc "Takes a ticket that waits out of the queue. `Koba.Releases.remove/1` does it for a release."
  def remove(id) do
    change(id, fn
      %{kind: "ticket"} = line, _ -> Repo.delete!(line)
      _release, _ -> Repo.rollback("This line is a release")
    end)
  end

  # The queue can start the ticket at the same moment, and then the line does not change.
  defp change(id, work) do
    result =
      Repo.transaction(fn ->
        waiting =
          Repo.all(
            from(l in QueueLine,
              where: is_nil(l.run_id) and is_nil(l.ended_at),
              order_by: l.id,
              lock: "FOR UPDATE"
            )
          )
          |> sort()

        case Enum.find(waiting, &(to_string(&1.id) == to_string(id))) do
          nil -> Repo.rollback("This work does not wait in the queue now")
          line -> work.(line, waiting)
        end
      end)

    with {:ok, _} <- result do
      Work.broadcast()
      :ok
    end
  end

  @doc "Starts the queue, also after a pause or after the stop of three failures. The failures count again from here."
  def start, do: save("on")

  @doc "The open steps end, and no other one starts."
  def pause, do: save("off")

  defp save(state) do
    :ok = Work.save_setting(queue: state, queue_since: DateTime.utc_now())
    # A held step goes on at once.
    if state == "on", do: Work.Server.places()
    :ok
  end

  ## What a page shows

  @doc "The tickets that wait, for `Koba.Work.of/2`."
  def waiting do
    for %{kind: "ticket", run_id: nil} = line <- open(), into: %{} do
      {{String.downcase(line.repository), line.number}, line}
    end
  end

  @doc "The queue with its state, the cost of the day, and each line with its text."
  def view do
    setting = Work.setting()
    lines = open()
    runs = runs(lines)
    facts = facts(setting)
    reasons = plan(waiting(lines, runs), facts)
    today = midnight()

    ended = Repo.all(from(l in QueueLine, where: l.ended_at >= ^today, order_by: l.ended_at))

    %{
      state: setting.queue,
      stop: if(setting.queue == "on", do: facts.stop && text({:stop, facts.stop})),
      capacity: facts.capacity,
      cost: facts.cost,
      use: use_text(),
      limit: setting.day_cost,
      works:
        for(
          line <- sort(lines),
          run = runs[line.run_id],
          do: %{line: line, run: run, phase: phase(line, run)}
        ),
      waits:
        for(
          {line, reason} <- reasons,
          do: %{
            line: line,
            reason: reason,
            text: if(reason, do: text(reason), else: "Starts now")
          }
        ),
      ended: with_releases(ended)
    }
  end

  defp phase(%{kind: "release"}, task),
    do: if(task.state == "failed", do: :failed, else: :working)

  defp phase(_line, run), do: Work.phase(run, Questions.open(run))

  @doc "What a line says about its wait."
  def text({:stop, :paused}), do: "Waits until you start the queue"

  def text({:stop, :failures}),
    do: "The queue stopped after #{@failures} failures one after the other. Look at them first"

  def text({:stop, {:cost, limit}}),
    do: "Waits, because the cost of today at API prices is at its limit of $#{money(limit)}"

  def text({:failures, repository}),
    do:
      "Waits after #{@failures} failures in #{repository}. Review them before you start this queue again."

  def text({:problem, text}), do: text
  def text(:later), do: "Is for later, so Koba does not start it"

  def text({:after, number, :run_ended_ticket_open}),
    do: "Waits until #{name(number)} is done. All its steps ended, and the ticket is still open"

  def text({:after, number, _state}), do: "Waits until #{name(number)} is done"

  def text({:release, text}), do: text

  def text({:places, target}),
    do: "Waits for a place. This computer can run #{tickets(target)} now."

  def text({:server, {server, target}}),
    do: "Waits for a place on #{server}. Its limit is #{tickets(target)}."

  def text({:limited, cause}),
    do:
      "Waits until the current work ends. The limit is one ticket, because #{Capacity.limit_text(cause)}."

  def text({:capacity, :disk}), do: "Waits for more free disk space on this computer."
  def text({:capacity, :memory}), do: "Waits for more free memory on this computer."
  def text({:capacity, _}), do: "Waits until this computer is less busy."

  defp tickets(1), do: "1 ticket"
  defp tickets(count), do: "#{count} tickets"

  @doc "What the queue does now, from `view/0`."
  def state_text(%{state: "on", stop: nil}), do: "The queue works"
  def state_text(%{state: "on", stop: text}), do: "The queue starts nothing now. #{text}"
  def state_text(%{state: "stopped"}), do: text({:stop, :failures})
  def state_text(_view), do: "The queue is paused"

  @doc "What a ticket of the queue does that has a run, or a release that started."
  def work_text(%{kind: "release"}, task), do: Releases.text(task)

  def work_text(line, run) do
    text =
      run.message ||
        if(run.state == "waits", do: "Waits for you", else: "Works on step #{run.step || 1}")

    text = if line.by_hand, do: "Started by hand. " <> text, else: text

    # A run that does not start waits, and it does not work (#168).
    case Work.not_started_since(run) do
      nil ->
        text

      since ->
        "Waits since #{Calendar.strftime(since, "%Y-%m-%d %H:%M UTC")}: the run does not start. " <>
          "Koba examines it. " <> text
    end
  end

  @doc "How a line of the queue ended."
  def end_text(%{kind: "release", release: %{} = task}), do: Releases.text(task)
  def end_text(%{problem: "" <> text}), do: text
  def end_text(%{done_at: nil, failed_at: nil}), do: "Stopped"
  def end_text(%{done_at: nil}), do: "Ended with an error"
  def end_text(_line), do: "Done"

  def money(cost), do: :erlang.float_to_binary(cost / 1, decimals: 2)

  defp name(number), do: if(number =~ "-", do: number, else: "#" <> number)

  ## The plan

  @doc """
  Says for each line that waits why it cannot start now, or nil when it starts. The lines are in their order.
  Count places on each computer. A waiting account releases its place. Tickets of one repository can work together,
  because each one has its own worktree. `conflict/2` holds a ticket before step 6 when it changes a code file of
  another ticket.
  A release has no agent, so the limit of the cost does not stop it. Only its Check and its Build take a place, and
  `Koba.Releases.begin/2` asks for it.
  """
  def plan(lines, facts) do
    {plan, _} =
      Enum.map_reduce(lines, facts.busy, fn
        %{kind: "release"} = line, busy ->
          {{line, release_reason(line, facts)}, busy}

        line, busy ->
          key = String.downcase(line.repository)
          node = node_for(line, facts.setting)
          target = if node, do: facts.setting.heavy_steps || 1, else: facts.capacity.target
          before = line.after && facts.state.(line.repository, line.after)

          reason =
            cond do
              line.problem -> {:problem, line.problem}
              line.due == "later" -> :later
              line.after && before != :done -> {:after, line.after, before}
              facts.stop -> {:stop, facts.stop}
              key in facts.failed -> {:failures, line.repository}
              target == 0 -> {:capacity, facts.capacity.cause}
              Map.get(busy, node, 0) >= target -> full(node, target, facts.capacity)
              true -> nil
            end

          if reason,
            do: {{line, reason}, busy},
            else: {{line, nil}, Map.update(busy, node, 1, &(&1 + 1))}
      end)

    plan
  end

  defp release_reason(line, facts) do
    key = String.downcase(line.repository)
    other = Map.get(facts, :releases, %{})[key]

    cond do
      line.problem -> {:problem, line.problem}
      line.due == "later" -> :later
      facts.stop && not match?({:cost, _}, facts.stop) -> {:stop, facts.stop}
      key in facts.failed -> {:failures, line.repository}
      other -> {:release, other}
      true -> nil
    end
  end

  defp full(nil, target, capacity) do
    if cause = Capacity.limited(capacity), do: {:limited, cause}, else: {:places, target}
  end

  defp full(server, target, _capacity), do: {:server, {server, target}}

  defp node_for(line, setting) do
    if Map.get(line.options, "place", setting.place) == "rex" do
      case String.trim(Map.get(line.options, "server", setting.server) || "") do
        "" -> nil
        server -> server
      end
    end
  end

  defp capacity(setting, working \\ []),
    do:
      Heavy.measure() |> Capacity.summary(Heavy.limits(setting), working, []) |> Capacity.agents()

  defp facts(setting) do
    works = Enum.filter(unfinished(), &(&1.state in ~w(pending starting working)))
    resting = resting()
    cost = cost()
    active = Enum.reject(works, &MapSet.member?(resting, &1.id))
    capacity = capacity(setting, for(%{held: nil} = run <- active, do: {run, run.step}))

    # A started ticket that waits for the computer needs the next free place, so no other ticket starts for it.
    places = Enum.filter(active, &(&1.held in [nil, "capacity"]))

    %{
      setting: setting,
      capacity: capacity,
      failed: failed_repositories(setting),
      stop: stop(setting, cost),
      cost: cost,
      busy: busy(places),
      releases: Releases.busy(),
      state: &state/2
    }
  end

  # The Check and the Build of a release have a place of this computer.
  defp busy(runs) do
    busy = Enum.frequencies_by(runs, & &1.server)
    Map.update(busy, nil, length(Releases.heavy()), &(&1 + length(Releases.heavy())))
  end

  defp stop(%{queue: "off"}, _cost), do: :paused
  defp stop(%{queue: "stopped"}, _cost), do: :failures

  defp stop(setting, cost) do
    if setting.day_cost && cost >= setting.day_cost, do: {:cost, setting.day_cost}
  end

  # A paused run has no place, so the queue starts another ticket. See `Koba.Work.Pause`.
  defp unfinished,
    do:
      Repo.all(
        from(r in Run, where: is_nil(r.finished_at) and is_nil(r.pause), order_by: r.started_at)
      )

  defp resting do
    Repo.all(
      from(a in Attempt,
        where: is_nil(a.finished_at) and a.resume_at > ^DateTime.utc_now(:second),
        select: a.run_id
      )
    )
    |> MapSet.new()
  end

  # The current executor uses the default Claude account on each computer.
  defp usage(server) do
    runs = from(r in Run, where: is_nil(r.finished_at))

    runs =
      if server,
        do: from(r in runs, where: r.server == ^server),
        else: from(r in runs, where: is_nil(r.server))

    Repo.one(
      from(a in Attempt,
        join: r in ^runs,
        on: r.id == a.run_id,
        where: is_nil(a.finished_at) and a.kind in ["claude", "fix"],
        where: a.resume_at > ^DateTime.utc_now(:second),
        select: max(a.resume_at)
      )
    )
  end

  @doc "The cost of the agents today, at the prices of the API."
  def cost do
    today = DateTime.truncate(midnight(), :second)
    steps = from(a in Attempt, where: a.started_at >= ^today)
    single = from(r in Run, where: r.mode == "single" and r.started_at >= ^today)
    (Repo.aggregate(steps, :sum, :cost) || 0.0) + (Repo.aggregate(single, :sum, :cost) || 0.0)
  end

  @doc """
  What the agents used today, as the text of `Koba.RunsReview.Usage.cost_text/1`: tokens for a subscription, and
  dollars for an API key. The limit of one day still counts the price of the API, see `cost/0`.
  """
  def use_text do
    today = DateTime.truncate(midnight(), :second)

    steps =
      Repo.all(
        from a in Attempt,
          where: a.started_at >= ^today and a.kind in ["claude", "fix"],
          select: map(a, [:kind, :payment, :cost, :tokens_in, :tokens_out])
      )

    single =
      Repo.all(
        from r in Run,
          where: r.mode == "single" and r.started_at >= ^today and r.cost > 0.0,
          select: r.cost
      )

    Koba.RunsReview.Usage.cost_text(
      Koba.RunsReview.Usage.parts(steps) ++ Enum.map(single, &{nil, &1, nil})
    )
  end

  defp midnight do
    utc =
      DateTime.utc_now()
      |> Schedule.to_local()
      |> NaiveDateTime.beginning_of_day()
      |> Schedule.to_utc()

    %{utc | microsecond: {0, 6}}
  end

  # The same state as on each page. Koba does not guess for a ticket that it does not know. See
  # `docs/specs/k90-one-true-state.md`.
  defp state(repository, number) do
    with {:ok, ticket} <- Board.ticket(repository, number(number)) do
      work = %{active: Work.active(), asking: Work.asking()}
      Board.with_agent(ticket, work).finding.state
    end
  end

  # GitHub has numbers, and Linear has texts.
  defp number(number), do: if(number =~ "-", do: number, else: String.to_integer(number))

  ## The work of the process

  @doc "Reads what the runs did, and starts what can start. Gives the runs that it started."
  def look do
    lines = open()
    runs = runs(lines)

    changed? =
      lines
      |> Enum.map(&record(&1, &1.run_id && runs[&1.run_id]))
      |> Enum.any?()

    if changed?, do: Work.broadcast()

    lines = open()
    runs = runs(lines)
    facts = facts(Work.setting())
    for {line, nil} <- plan(waiting(lines, runs), facts), run = start_line(line), do: run
  end

  # `Koba.Releases` saves what a release did.
  defp record(%{kind: "release"}, _task), do: nil

  # The owner started this ticket by hand.
  defp record(%{run_id: nil} = line, _run) do
    with %Run{} = run <- Work.of(Work.active(), line),
         do: update(line, run_id: run.id, by_hand: true, problem: nil)
  end

  # Koba ended before the run started.
  defp record(line, nil), do: update(line, run_id: nil)

  defp record(line, run) do
    questions = Questions.open(run)
    phase = Work.phase(run, questions)
    now = DateTime.utc_now()

    failed? =
      phase == :failed or
        (phase == :decision and Enum.any?(questions, &match?(%Question{reason: "koba:limit"}, &1)))

    changes =
      if(failed? and line.failed_at == nil,
        do: [failed_at: now, failure: failure(run)],
        else: []
      ) ++
        if(phase == :done, do: [done_at: now], else: []) ++
        if(phase in [:done, :open] or run.finished_at, do: [ended_at: now], else: []) ++
        ended(phase)

    if changes != [], do: update(line, changes)
  end

  # These two ends are no failure, and the ticket after this one looks at the ticket itself.
  defp ended(:open), do: [problem: "All steps ended. The ticket was still open"]
  defp ended(:closed), do: [problem: "Ended, because the ticket closed"]
  defp ended(_phase), do: []

  # A ticket that failed and then came to its end counts two times, and the end is the later one.
  defp failed_repositories(%{queue: "on", queue_since: %DateTime{} = since}) do
    lines =
      Repo.all(from(l in QueueLine, where: l.failed_at > ^since or l.done_at > ^since))

    # A wait for a computer or an account is not a failure of the repository, so it never counts.
    groups =
      for(
        line <- lines,
        {result, time} <- [failed: line.failed_at, done: line.done_at],
        time != nil and DateTime.after?(time, since),
        not (result == :failed and line.failure == "infrastructure"),
        do: {String.downcase(line.repository), result, time, line.failure}
      )
      |> Enum.group_by(&elem(&1, 0))

    # Three failures stop the repository only when they have the same class. Three unrelated ones do not.
    for {repository, events} <- groups,
        last = events |> Enum.sort_by(&elem(&1, 2), {:desc, DateTime}) |> Enum.take(@failures),
        length(last) == @failures and Enum.all?(last, &match?({_, :failed, _, _}, &1)),
        last |> Enum.map(&elem(&1, 3)) |> Enum.uniq() |> length() == 1,
        into: MapSet.new(),
        do: repository
  end

  defp failed_repositories(_), do: MapSet.new()

  # The class of the problem that stops the run now. See `Koba.Work.Problem`.
  defp failure(run) do
    case Koba.Work.Problem.current(run, Attempts.list(run)) do
      %{class: class} -> class
      nil -> nil
    end
  end

  # `Koba.Releases.Server` does its parts, so there is no run.
  defp start_line(%{kind: "release"} = line) do
    Releases.start(line)
    nil
  end

  defp start_line(line) do
    id = Ecto.UUID.generate()
    # The owner can remove the line in this time.
    free = from(l in QueueLine, where: l.id == ^line.id and is_nil(l.run_id))

    with {1, _} <- Repo.update_all(free, set: [run_id: id] ++ QueueLine.workspace(line)),
         {:ok, ticket} <- ticket(line.repository, number(line.number)),
         # The same look at the workspace as the page has before a start. See K71.
         {:ok, run} <- Work.start_checked(ticket, line.options, id, line.workspace_id) do
      run
    else
      {0, _} ->
        nil

      {:error, text} ->
        # When a person was first, the next look finds this run.
        text = if Work.of(Work.active(), line), do: nil, else: text

        Repo.update_all(from(l in QueueLine, where: l.id == ^line.id),
          set: [run_id: nil, problem: text]
        )

        Work.broadcast()
        nil
    end
  end

  defp ticket(repository, number) do
    case Board.ticket(repository, number) do
      {:ok, %{finding: %{rule: "issue_closed"}}} -> {:error, "This ticket is closed"}
      {:ok, ticket} -> {:ok, ticket}
      _ -> {:error, "Koba does not find this ticket"}
    end
  end

  ## The next step of a ticket of the queue

  @doc """
  Why the queue holds this step of a run, or nil. Only for a transaction that also starts the step, because two
  tickets can come to their files at the same time. A release also holds a ticket that is not in the queue.
  """
  def hold(run, step, attempts, kind \\ nil), do: hold(run, step, attempts, kind, 0)

  defp hold(run, step, attempts, kind, pending) do
    Releases.hold(run, step, attempts, kind) || integration(run, step, kind) ||
      correction(run, step, kind) || hold_mine(run, step, attempts, kind, pending)
  end

  # The review of the runs found a cause that makes this run wrong, and its correction is not done (#168).
  defp correction(_run, _step, nil), do: nil
  defp correction(run, step, _kind), do: Koba.RunsReview.Hold.reason(run, step)

  # The steps from the push to the release. Before them, the tickets of one repository work together.
  @integration 12..16

  # Only one ticket of a repository integrates at a time, so two pushes and two versions never cross. The ticket
  # that started its step 12 first keeps its turn until its step 16 ends, or until its run ends.
  defp integration(run, step, kind) when step in @integration and kind != nil do
    Repo.query!("select pg_advisory_xact_lock($1)", [@lock])
    key = String.downcase(run.repository)
    first..last//_ = @integration

    other =
      Repo.one(
        from(r in Run,
          join: a in Attempt,
          on: a.run_id == r.id,
          where: is_nil(r.finished_at) and r.id != ^run.id,
          where: fragment("lower(?)", r.repository) == ^key,
          where: r.step >= ^first and r.step <= ^last,
          where: not a.old and a.step >= ^first and a.step <= ^last,
          order_by: [a.started_at, r.id],
          limit: 1
        )
      )

    # This run already has its turn.
    mine? =
      Repo.exists?(
        from(a in Attempt,
          where: a.run_id == ^run.id and not a.old and a.step >= ^first and a.step <= ^last
        )
      )

    if other && not mine?,
      do:
        {:integration,
         "#{Heavy.name(other)} integrates now (steps #{first} to #{last}), and only one ticket of " <>
           "#{run.repository} integrates at a time"}
  end

  defp integration(_run, _step, _kind), do: nil

  defp hold_mine(run, step, attempts, kind, pending) do
    mine =
      from(l in QueueLine, where: l.run_id == ^run.id and is_nil(l.ended_at) and not l.by_hand)

    if Repo.exists?(mine) do
      Repo.query!("select pg_advisory_xact_lock($1)", [@lock])
      setting = Work.setting()

      cond do
        setting.queue == "off" ->
          :paused

        time = if(kind in ["claude", "fix"], do: usage(run.server)) ->
          {:usage, time}

        step in @changes and not changes?(attempts) ->
          conflict(run, attempts) || pressure(run, setting, kind, pending)

        true ->
          pressure(run, setting, kind, pending)
      end
    end
  end

  defp changes?(attempts), do: Enum.any?(attempts, &(&1.step in @changes and not &1.old))

  # The plans of two tickets name the same code file, and the other ticket changes its files now. A ticket knows
  # its files from its steps 3 and 5, so this is the first point where Koba can hold it. See #154.
  defp conflict(run, attempts) do
    files = files(attempts)

    unfinished()
    |> Enum.filter(
      &(&1.id != run.id and &1.mode == "steps" and same?(&1.repository, run.repository))
    )
    |> Enum.reject(&(Work.phase(&1, Questions.open(&1)) in [:done, :open, :closed]))
    # A run that waits for a correction changes no file now, and it must not hold its own correction.
    |> Enum.reject(&(&1.held == "correction"))
    |> Enum.find_value(fn other ->
      theirs = Attempts.list(other)
      common = if changes?(theirs), do: Enum.filter(files, &(&1 in files(theirs))), else: []
      file = Enum.find(common, &(&1 not in together(run, common)))
      file && {:files, other, file}
    end)
  end

  defp files(attempts) do
    handoffs = Attempts.handoffs(attempts)
    Enum.flat_map([3, 5], &((handoffs[&1] || %{})["files"] || [])) |> Enum.uniq()
  end

  # The files that do not hold a ticket. The rule is in the Git attributes of the repository, and Koba has no list
  # of names: `merge=union` is a list of entries, and `-koba-hold` is a file that the integration joins. Without
  # an answer of Git, each file holds.
  defp together(_run, []), do: []

  defp together(run, files) do
    arguments = ["check-attr", "-z", "merge", "koba-hold", "--" | files]

    with false <- Koba.ServerMode.on?(),
         true <- is_binary(run.clone) and File.dir?(run.clone),
         {text, 0} <- Koba.Program.cmd("git", arguments, cd: run.clone, stderr_to_stdout: true) do
      for [file, name, value] <- text |> String.split(<<0>>) |> Enum.chunk_every(3),
          {name, value} in [{"merge", "union"}, {"koba-hold", "unset"}],
          uniq: true,
          do: file
    else
      _ -> []
    end
  end

  defp pressure(_run, _setting, nil, _pending), do: nil

  defp pressure(run, setting, _kind, pending) do
    budget = if run.server, do: %{target: setting.heavy_steps || 1}, else: capacity(setting)

    cond do
      budget.target == 0 ->
        {:capacity, budget.cause}

      pending >= budget.target or full?(run, budget.target - pending) ->
        full(run.server, budget.target, budget)

      true ->
        nil
    end
  end

  defp full?(run, target) do
    # A pending ticket may be waiting for this same lock. Only count admitted work.
    active =
      from(r in Run,
        where: is_nil(r.finished_at) and r.id != ^run.id and is_nil(r.pause),
        where: r.state in ["pending", "starting", "working"] and is_nil(r.held)
      )

    active =
      if run.server,
        do: from(r in active, where: r.server == ^run.server),
        else: from(r in active, where: is_nil(r.server))

    count =
      Repo.one(
        from(r in active,
          left_join: a in Attempt,
          on:
            a.run_id == r.id and is_nil(a.finished_at) and
              a.state in ["starting", "working", "waits"],
          where:
            r.mode == "single" or
              (not is_nil(a.id) and
                 (is_nil(a.resume_at) or a.resume_at <= ^DateTime.utc_now(:second))),
          select: count(r.id, :distinct)
        )
      )

    count = if run.server, do: count, else: count + length(Releases.heavy())
    count >= target
  end

  @doc "The name of a reason in `held` of a run."
  def held(:paused), do: "paused"
  def held({:usage, _}), do: "quota"
  def held({:capacity, _}), do: "capacity"
  def held({cause, _}) when cause in [:places, :server, :limited], do: "capacity"
  def held({:release, _text}), do: "release"
  def held({:integration, _text}), do: "integration"
  def held({:files, _run, _file}), do: "files"
  def held({:correction, _ticket, _title}), do: "correction"

  def step_text(step, :paused),
    do:
      "Step #{step} is in the queue, and the queue is paused. It starts when you continue the queue."

  def step_text(step, {:usage, time}),
    do:
      "Step #{step} is in the queue. It waits for the Claude account until #{Koba.Tasks.clock(time)}, and then it starts by itself."

  def step_text(step, {cause, _} = reason) when cause in [:capacity, :places, :server, :limited],
    do: "Step #{step} is in the queue. " <> text(reason)

  def step_text(step, {:release, text}), do: "Step #{step} is in the queue, because #{text}."

  def step_text(step, {:integration, text}),
    do: "Step #{step} is in the queue, because #{text}."

  def step_text(step, {:files, run, file}),
    do:
      "Step #{step} is in the queue. It waits for #{Heavy.name(run)}, because both tickets change the " <>
        "code file #{file}."

  def step_text(step, {:correction, ticket, title}),
    do:
      "Step #{step} waits for the correction of ticket #{ticket.number} of #{ticket.repository}. The " <>
        "review of the runs found a cause that makes this run wrong: #{title}. Koba continues this run " <>
        "by itself when the correction is done."

  @doc "Gives the IDs of the held runs that can go on, and tells the others for what they wait."
  def ready do
    held =
      from(r in Run,
        where: is_nil(r.finished_at) and not is_nil(r.held),
        order_by: [r.queued_at, r.id]
      )

    # The runner checks again under the lock. Count this batch before its attempts exist.
    {ids, _} =
      Enum.reduce(Repo.all(held), {[], %{}}, fn run, {ids, counts} ->
        pending = Map.get(counts, run.server, 0)

        if ready?(run, pending),
          do: {[run.id | ids], Map.put(counts, run.server, pending + 1)},
          else: {ids, counts}
      end)

    Enum.reverse(ids)
  end

  defp ready?(run, pending) do
    kind = if run.held == "quota", do: "claude", else: "program"

    {:ok, reason} =
      Repo.transaction(fn -> hold(run, run.step, Attempts.list(run), kind, pending) end)

    if reason, do: Heavy.tell(run, step_text(run.step, reason))

    # A run that waited for another reason can wait for a correction now, and the other way. The name of the
    # reason says it to the page and to the stalls.
    name = reason && held(reason)

    if name != run.held and "correction" in [name, run.held],
      do:
        Repo.update_all(from(r in Run, where: r.id == ^run.id and not is_nil(r.queued_at)),
          set: [held: name]
        )

    reason == nil
  end

  ## The lines

  # A ticket that is set aside is out of the order of the queue. See `Koba.Work.Aside`.
  defp open,
    do:
      with_releases(
        Repo.all(from(l in QueueLine, where: is_nil(l.ended_at) and is_nil(l.aside_at)))
      )

  defp with_releases(lines) do
    tasks = Releases.of(lines)
    for line <- lines, do: %{line | release: tasks[line.id]}
  end

  # The run of a ticket, or the task of a release that started.
  defp runs(lines) do
    ids = for %{run_id: id, kind: "ticket"} when id != nil <- lines, do: id

    tasks =
      for %{run_id: id, release: %{} = task} when id != nil <- lines, into: %{}, do: {id, task}

    Map.merge(tasks, Map.new(Repo.all(from(r in Run, where: r.id in ^ids)), &{&1.id, &1}))
  end

  defp waiting(lines, runs), do: lines |> Enum.reject(&runs[&1.run_id]) |> sort()

  defp sort(lines),
    do:
      Enum.sort_by(
        lines,
        &{Enum.find_index(@due, fn due -> due == &1.due end), &1.position, &1.id}
      )

  defp update(line, changes),
    do: line |> Ecto.Changeset.change(changes ++ QueueLine.workspace(line)) |> Repo.update!()

  defp same?(one, other), do: String.downcase(one) == String.downcase(other)
end
