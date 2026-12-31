defmodule Koba.Work.Stalls do
  @moduledoc """
  What does not go on now, and who must act. Each stall has a kind, a cause, the next actor, and a deadline.
  The kinds are a stale draft, a failed check, a missing test, a quota limit, and a node that does not answer.

  The deadline is the time at which the wait ends by itself, or the time after which the stall is late. Each
  stall has one. A stall of one ticket never stops another ticket, so the list only tells. `Koba.Work.Problem` groups the
  failures of one run. This module looks at all runs, the drafts, and the computers.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Computers
  alias Koba.Computers.Connections
  alias Koba.Planner.{Item, Plan}
  alias Koba.Pulls
  alias Koba.Repo
  alias Koba.Work.{Attempt, Question, Run, StallMark}

  @kinds ~w(draft check test quota node)
  # A draft of a ticket is stale after so many days, and late after so many more.
  @draft_days 3
  @draft_late_days 7
  # Koba acts by itself in this time. After it, the stall is late.
  @koba_minutes 30
  # The owner has this time for a decision before the stall is late.
  @owner_hours 24
  # A computer that was not connected for this time is a stall.
  @node_minutes 10

  @type t :: %{
          key: String.t(),
          kind: String.t(),
          repository: String.t() | nil,
          number: String.t() | nil,
          title: String.t(),
          cause: String.t(),
          actor: String.t(),
          next: String.t(),
          since: DateTime.t() | nil,
          deadline: DateTime.t() | nil,
          late: boolean(),
          item: integer() | nil,
          url: String.t() | nil
        }

  def kinds, do: @kinds

  @doc "The name of a kind for a page."
  def kind_text("draft"), do: "Stale draft"
  def kind_text("check"), do: "Failed check"
  def kind_text("test"), do: "Missing test"
  def kind_text("quota"), do: "Quota limit"
  def kind_text("node"), do: "Node without an answer"

  @doc """
  All stalls, the late ones first, and then the oldest first. `:drafts` are the old draft pull requests
  that the page already has, from `Koba.Delivery.drafts/2`. `:repository` keeps only one repository.
  """
  @spec list(keyword()) :: [t()]
  def list(options \\ []) do
    now = options[:now] || DateTime.utc_now(:second)
    only = options[:repository]

    (runs(now) ++ plan_drafts(now) ++ pull_drafts(options[:drafts] || [], now) ++ nodes(now))
    |> Enum.filter(&(only in [nil, ""] or &1.repository == nil or same?(&1.repository, only)))
    # A stall without a known start has its deadline from this look.
    |> Enum.map(&Map.update!(&1, :deadline, fn deadline -> deadline || owner_deadline(now) end))
    |> Enum.map(&Map.put(&1, :late, late?(&1, now)))
    |> Enum.sort_by(&{not &1.late, &1.since && DateTime.to_unix(&1.since)})
  end

  @doc "The number of the stalls of each kind."
  def counts(stalls),
    do: Map.new(@kinds, fn kind -> {kind, Enum.count(stalls, &(&1.kind == kind))} end)

  defp late?(%{deadline: nil}, _now), do: false

  defp late?(%{deadline: deadline, actor: "Koba", kind: "quota"}, now),
    # The limit ended, and the step did not start again.
    do: DateTime.diff(now, deadline, :minute) > @koba_minutes

  defp late?(%{deadline: deadline}, now), do: DateTime.after?(now, deadline)

  defp same?(one, other), do: String.downcase(one) == String.downcase(other)

  ## The runs

  # The last attempt of each active run with steps says if the run goes on.
  defp runs(now) do
    runs = Repo.all(from r in Run, where: is_nil(r.finished_at) and r.mode == "steps")
    ids = Enum.map(runs, & &1.id)

    # Without the lines and the prompt, which can be large.
    last =
      from(a in Attempt,
        where: a.run_id in ^ids and not a.old,
        distinct: a.run_id,
        order_by: [a.run_id, desc: a.position],
        select:
          map(
            a,
            ~w(id run_id step kind state message proof resume_at unanswered_at started_at finished_at)a
          )
      )
      |> Repo.all()
      |> Map.new(&{&1.run_id, &1})

    asked =
      from(q in Question,
        where: q.run_id in ^ids and q.state == "open",
        group_by: q.run_id,
        select: {q.run_id, min(q.asked_at)}
      )
      |> Repo.all()
      |> Map.new()

    for run <- runs, stall <- of_run(run, last[run.id], asked[run.id], now), do: stall
  end

  # A run that waits for a correction of the review has a known reason and a known end. It is no stall (#168).
  defp of_run(%{held: "correction"}, _attempt, _asked, _now), do: []

  defp of_run(run, attempt, asked, now) do
    held(run, now) ++ if(attempt, do: of_attempt(run, attempt, asked, now), else: [])
  end

  # The queue holds the next step until the account has its limit back.
  defp held(%{held: "quota"} = run, _now) do
    [
      stall(
        run,
        "quota",
        "The account of the model is at its limit, so step #{run.queued_step || run.step} waits.",
        actor: "Koba",
        next: "Koba starts the step when the limit ends.",
        since: run.queued_at,
        # The run does not keep the end of the limit. A wait that is longer than this time is late.
        deadline: owner_deadline(run.queued_at)
      )
    ]
  end

  defp held(_run, _now), do: []

  # A limit of the model. The same conversation goes on at the time that the model gave.
  defp of_attempt(run, %{state: "waits", resume_at: %DateTime{} = at} = attempt, _asked, _now) do
    [
      stall(run, "quota", text(attempt.message, "The model is at its limit."),
        actor: "Koba",
        next: "Koba goes on with step #{attempt.step} at this time.",
        since: attempt.started_at,
        deadline: at
      )
    ]
  end

  # Rex does not say if the program works.
  defp of_attempt(run, %{unanswered_at: %DateTime{} = since} = attempt, _asked, now)
       when attempt.state in ~w(starting working) do
    limit = Map.get(Application.get_env(:koba, :work_limits, %{}), :rex, 300)
    asked = DateTime.add(since, limit)
    cause = "#{place(run)} does not say if the program of step #{attempt.step} works."

    # After the time of Koba, the runner asks the owner. See `Koba.Work.Runner.unanswered?/1`.
    fields =
      if DateTime.after?(now, asked),
        do: [
          actor: "Owner",
          next: "Look at #{place(run)}, and then go on or stop on the page of the ticket.",
          deadline: owner_deadline(asked)
        ],
        else: [
          actor: "Koba",
          next: "Koba asks again. After the deadline, it asks you.",
          deadline: asked
        ]

    [stall(run, "node", cause, [since: since] ++ fields)]
  end

  defp of_attempt(run, %{state: "failed", proof: proof} = attempt, asked, now)
       when is_map(proof) do
    cond do
      proof["rex_launch"] in ~w(pending unknown) or proof["effect"] == "unknown" ->
        [
          stall(
            run,
            "node",
            text(attempt.message, "Koba does not know the result of step #{attempt.step}."),
            actor: "Owner",
            next:
              "Look at the result on #{place(run)}. Koba does not do this operation again by itself.",
            since: ended(attempt),
            deadline: owner_deadline(asked || ended(attempt))
          )
        ]

      attempt.kind == "program" ->
        [check(run, attempt, asked, now)]

      true ->
        []
    end
  end

  defp of_attempt(run, %{state: "changes_needed"} = attempt, asked, now),
    do: [check(run, attempt, asked, now)]

  # The gate of an action found that the evidence is not complete.
  defp of_attempt(
         run,
         %{state: "returned", proof: %{"missing" => [_ | _] = missing}} = attempt,
         asked,
         _now
       ) do
    names = Enum.map(missing, & &1["name"])
    owner? = asked != nil or Enum.any?(names, &(&1 in ~w(control results person)))

    step =
      missing |> Enum.map(& &1["step"]) |> Enum.filter(&is_integer/1) |> Enum.min(fn -> nil end)

    [
      stall(run, "test", Enum.map_join(missing, " ", &text(&1["text"], "Evidence is missing.")),
        actor: if(owner?, do: "Owner", else: "Koba"),
        next:
          cond do
            owner? -> "Give your decision on the page of the ticket."
            step -> "Koba goes back to step #{step}, which makes the missing evidence."
            true -> "Koba asks you, because no step can make this evidence."
          end,
        since: ended(attempt),
        deadline: deadline(owner?, asked || ended(attempt))
      )
    ]
  end

  defp of_attempt(_run, _attempt, _asked, _now), do: []

  defp check(run, attempt, asked, _now) do
    owner? = asked != nil or match?(%{"refused" => true}, attempt.proof)

    stall(run, "check", text(attempt.message, "A check of step #{attempt.step} failed."),
      actor: if(owner?, do: "Owner", else: "Koba"),
      next:
        if(owner?,
          do: "Give your decision on the page of the ticket.",
          else: "Koba corrects the change and runs the check again."
        ),
      since: ended(attempt),
      deadline: deadline(owner?, asked || ended(attempt))
    )
  end

  # An attempt that has no end in its record counts from its start.
  defp ended(attempt), do: attempt.finished_at || attempt.started_at

  defp deadline(true, since), do: owner_deadline(since)
  defp deadline(false, nil), do: nil
  defp deadline(false, since), do: DateTime.add(since, @koba_minutes, :minute)

  defp owner_deadline(nil), do: nil
  defp owner_deadline(since), do: DateTime.add(since, @owner_hours, :hour)

  defp place(%{place: "rex", server: nil}), do: "Rex on this computer"
  defp place(%{place: "rex", server: server}), do: "Rex on #{server}"
  defp place(_run), do: "This computer"

  defp stall(run, kind, cause, fields) do
    %{
      key: "#{kind}:#{run.id}",
      kind: kind,
      repository: run.repository,
      number: run.number,
      title: run.title || "",
      cause: cause,
      actor: fields[:actor],
      next: fields[:next],
      since: fields[:since],
      deadline: fields[:deadline],
      item: nil,
      url: nil
    }
  end

  defp text(text, default) when text in [nil, ""], do: default
  defp text(text, _default), do: text |> String.split("\n") |> hd() |> String.slice(0, 300)

  ## The drafts

  # A draft of a ticket that the owner did not add, change, or remove.
  defp plan_drafts(now) do
    rows =
      Repo.all(
        from i in Item,
          join: p in Plan,
          on: p.id == i.plan_id,
          where: i.state in ["draft", "unsure"],
          select: {i, p.repository, p.created_at}
      )

    marks = marks(for {item, _, _} <- rows, do: draft_key(item.id))

    for {item, repository, created_at} <- rows,
        since = marks[draft_key(item.id)] || created_at,
        since != nil,
        DateTime.diff(now, since, :day) >= @draft_days do
      %{
        key: draft_key(item.id),
        kind: "draft",
        repository: repository,
        number: nil,
        title: item.title || "",
        cause:
          if(item.state == "unsure",
            do: "Koba does not know if the tracker has this ticket. #{item.error}",
            else: "The draft of this ticket waits for #{DateTime.diff(now, since, :day)} days."
          ),
        actor: "Owner",
        next: "Add the draft to the tracker on the page Plan, keep it for later, or discard it.",
        since: since,
        deadline: DateTime.add(since, @draft_late_days, :day),
        item: item.id,
        url: nil
      }
    end
  end

  # A draft pull request without an update. The page has them from the saved reads.
  defp pull_drafts(drafts, _now) do
    for draft <- drafts do
      since = draft.read_at && DateTime.add(draft.read_at, -draft.days, :day)

      %{
        key: "pull:#{draft.url}",
        kind: "draft",
        repository: draft.repository,
        number: to_string(draft.number),
        title: draft.title || "",
        cause: "The draft pull request has no update for #{draft.days} days.",
        actor: if(draft.assignee, do: "@#{draft.assignee}", else: "Owner"),
        next: "#{draft.next}.",
        since: since,
        # The draft is stale after the quiet days, and late after the same days as a draft of a ticket.
        deadline: since && DateTime.add(since, Pulls.quiet_days() + @draft_late_days, :day),
        item: nil,
        url: draft.url
      }
    end
  end

  defp draft_key(id), do: "draft:#{id}"

  defp marks([]), do: %{}

  defp marks(keys),
    do: Map.new(Repo.all(from m in StallMark, where: m.key in ^keys, select: {m.key, m.kept_at}))

  @doc """
  The owner keeps a stale draft of a ticket for later. Its time starts again, so it is not stale for some
  days. It changes nothing in a tracker.
  """
  def keep_draft(item_id) do
    case Repo.get(Item, item_id) do
      %Item{state: state} = item when state in ["draft", "unsure"] ->
        Repo.insert!(%StallMark{key: draft_key(item.id), kept_at: DateTime.utc_now(:second)},
          on_conflict: {:replace, [:kept_at]},
          conflict_target: :key
        )

        {:ok, item}

      %Item{} ->
        {:error, "This item is a ticket now"}

      nil ->
        {:error, "Koba does not know this draft"}
    end
  end

  @doc "The owner discards a stale draft of a ticket. A ticket in a tracker stays."
  def discard_draft(item_id) do
    case Repo.get(Item, item_id) do
      nil ->
        {:error, "Koba does not know this draft"}

      item ->
        with :ok <- Koba.Planner.drop(item) do
          Repo.delete_all(from m in StallMark, where: m.key == ^draft_key(item.id))
          {:ok, item}
        end
    end
  end

  ## The computers

  # A computer that was connected before and is not connected now. Work that needs no other computer goes on.
  defp nodes(now) do
    connected = Connections.list()

    for computer <- Computers.list(),
        computer.id not in connected,
        computer.last_seen_at != nil,
        DateTime.diff(now, computer.last_seen_at, :minute) >= @node_minutes do
      %{
        key: "node:#{computer.id}",
        kind: "node",
        repository: nil,
        number: nil,
        title: computer.name,
        cause: "The connector of #{computer.name} is not connected.",
        actor: "Owner",
        next: "Start the connector on #{computer.name}. Work on other computers goes on.",
        since: DateTime.truncate(computer.last_seen_at, :second),
        deadline: owner_deadline(DateTime.truncate(computer.last_seen_at, :second)),
        item: nil,
        url: nil
      }
    end
  catch
    # The process that knows the connections starts again now.
    :exit, _reason -> []
  end

  @doc "The stall with the fields that the API shows."
  def view(stall), do: Map.put(stall, :kind_text, kind_text(stall.kind))
end
