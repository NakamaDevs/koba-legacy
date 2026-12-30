defmodule Koba.Notices do
  @moduledoc """
  The notifications that Koba keeps until the owner acts. See
  `docs/specs/k49-notifications-and-discord.md`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Computers, Repo, Tasks, Work}
  alias Koba.Notices.{Discord, Message, Notice}
  alias Koba.Tasks.Alert
  alias Koba.Work.{Attempt, Attempts, Question, Run}

  @topic "notices"
  @kept 90

  @doc "The process gets `:notices_changed`."
  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)

  def broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :notices_changed)

  ## Read

  def open_count, do: Repo.aggregate(from(n in Notice, where: n.state != "done"), :count)

  @doc "The newest open ones, with their messages."
  def open(limit), do: list(from(n in Notice, where: n.state != "done"), limit)

  @doc "The newest done ones, with their messages."
  def done(limit), do: list(from(n in Notice, where: n.state == "done"), limit)

  defp list(query, limit) do
    from(n in query,
      order_by: [desc: n.last_at, desc: n.id],
      limit: ^limit,
      preload: [:message, :answer]
    )
    |> Repo.all()
  end

  @doc "One notification, or nil. The identifier can come from an address."
  def get(id) do
    case Ecto.Type.cast(:id, id) do
      {:ok, id} when id in 1..9_000_000_000_000_000_000 -> Repo.get(Notice, id)
      _ -> nil
    end
  end

  @doc "The address in Koba that opens the place of a notification, or its tab in Rex."
  def path(notice, place \\ :ticket)
  def path(notice, :ticket), do: "/notifications/#{notice.id}"
  def path(notice, :rex), do: "/notifications/#{notice.id}/rex"

  @doc """
  Shows the newest tab of the run in the Rex app. Gives `:ok`, `:closed` when only the session is there, or
  an error.
  """
  def show_in_rex(%{rex: true} = notice) do
    case Work.get(notice.run_id) do
      %{session: "" <> _} = run ->
        tab = run |> Attempts.list() |> Attempts.tab()
        Work.Rex.show(run, tab && tab.block)

      _ ->
        {:error, "This run has no session in Rex"}
    end
  end

  def show_in_rex(_notice), do: {:error, "This run works without Rex"}

  ## Write

  @doc """
  Keeps the stop of a run. An older one of the same run is then done, because the ticket has one state.
  """
  def stopped(run, kind, text, key) do
    settle()
    now = now()

    # Discord gets the new message, and no answer to the old one.
    from(n in Notice, where: n.run_id == ^run.id and is_nil(n.settled_at))
    |> finish_all(settled_at: now, discord: false)

    add(%{
      key: "run:#{run.id}:#{key}",
      kind: to_string(kind),
      text: text,
      run: run,
      discord: kind in [:question, :failed] and Discord.on?(run.repository)
    })
  end

  @doc "Keeps that a step waits for another person, or that it has a slow command (`slow`)."
  def waits(run, text, what \\ "person") do
    attempt = run |> Attempts.list() |> Attempts.open()
    id = attempt && attempt.id
    add(%{key: "#{what}:#{id || run.id}", kind: "person", text: text, subject: id, run: run})
  end

  @doc "Keeps the good end of a review. A bad end gives a warning."
  def review(run, name) do
    add(%{
      key: "review:#{run.task_id}",
      kind: "review",
      source: "Task",
      title: name,
      text: "The review is ready.",
      path: Tasks.path(run.task_id, run.id)
    })
  end

  @doc "Keeps the new warnings of the tasks."
  def warnings(alerts) do
    for alert <- alerts do
      add(%{
        key: "warning:#{alert.task_id}:#{alert.kind}:#{alert.subject}",
        kind: "warning",
        source: "Task",
        title: (Tasks.find(alert.task_id) || %{"name" => alert.task_id})["name"],
        text: alert.text,
        path: Tasks.path(alert.task_id),
        subject: to_string(alert.id)
      })
    end
  end

  @doc "Keeps a new serious finding of the page Security. See `Koba.Security`."
  def security(finding) do
    add(%{
      key: "security:#{finding.repository}:#{finding.package}:#{finding.advisory}",
      kind: "warning",
      source: "Security",
      title: finding.repository,
      text:
        "#{finding.package} #{finding.version} has the advisory #{finding.advisory} (#{finding.severity}).",
      path: "/security?repo=#{URI.encode_www_form(finding.repository)}",
      repository: finding.repository
    })
  end

  @doc "Keeps what is new for the owner on the page People, as one notification for all items."
  def people(text, subject) do
    add(%{
      key: "people",
      kind: "warning",
      source: "People",
      title: "New for you",
      text: text,
      path: "/people",
      subject: subject
    })
  end

  @doc "Keeps the number of the open requests for access, as one notification. Koba sends no email (#57)."
  def access(count) do
    add(%{
      key: "access:#{Date.utc_today()}",
      kind: "warning",
      source: "Accounts",
      title: "Requests for access",
      text: "#{count} #{if count == 1, do: "account asks", else: "accounts ask"} for access.",
      path: "/accounts",
      subject: "access"
    })
  end

  @doc "Keeps that a computer disconnected. A computer that the owner removed gives nothing."
  def computer_gone(id) do
    if computer = Computers.get(id) do
      add(%{
        key: "computer:#{id}",
        kind: "computer",
        source: "Computer",
        title: computer.name,
        text: "The computer disconnected.",
        path: "/computers/#{id}",
        subject: id
      })
    end
  end

  def computer_removed(id) do
    count = from(n in Notice, where: n.key == ^"computer:#{id}") |> finish_all([])
    if count > 0, do: broadcast()
    :ok
  end

  defp add(%{run: run} = fields) do
    fields
    |> Map.delete(:run)
    |> Map.merge(%{
      source: "Agent",
      title: run.title || "",
      path: "/tickets/#{run.repository}/#{run.number}",
      repository: run.repository,
      number: run.number,
      run_id: run.id,
      workspace_id: Map.get(run, :workspace_id),
      rex: run.place == "rex"
    })
    |> add()
  end

  # Gives the notification. An open one of the same event gets the new text and a higher count.
  defp add(fields) do
    now = now()
    # A notification without a run is of the workspace of this Koba (#122).
    fields = Map.put_new_lazy(fields, :workspace_id, fn -> workspace_id(fields[:repository]) end)

    again =
      from(n in Notice,
        update: [
          inc: [count: 1],
          set: [
            state: "new",
            title: ^fields.title,
            text: ^fields.text,
            path: ^fields.path,
            subject: ^fields[:subject],
            last_at: ^now
          ]
        ]
      )

    notice =
      Notice
      |> struct!(Map.merge(fields, %{first_at: now, last_at: now}))
      |> Repo.insert!(
        on_conflict: again,
        conflict_target: {:unsafe_fragment, "(key) WHERE state <> 'done'"},
        returning: true
      )

    broadcast()
    notice
  end

  defp workspace_id(repository),
    do: Koba.Workspaces.Identity.id(Application.fetch_env!(:koba, :workspace), repository)

  @doc "The owner saw these."
  def see(ids) do
    {count, _} =
      Repo.update_all(from(n in Notice, where: n.id in ^ids and n.state == "new"),
        set: [state: "seen"]
      )

    if count > 0, do: broadcast()
    :ok
  end

  @doc "The owner is done with this one. This answers no question."
  def finish(id) do
    finish_all(from(n in Notice, where: n.id == ^id), [])
    broadcast()
  end

  def finish_open do
    finish_all(from(n in Notice, where: n.state != "done"), [])
    broadcast()
  end

  # Gives how many were not done. For the other ones, the first time stays.
  defp finish_all(query, more) do
    ids = Repo.all(from(n in query, select: n.id))
    open = from(n in Notice, where: n.id in ^ids and n.state != "done")
    {count, _} = Repo.update_all(open, set: [state: "done", done_at: now()])
    if more != [], do: Repo.update_all(from(n in Notice, where: n.id in ^ids), set: more)
    count
  end

  @doc """
  Marks each notification whose cause is gone, and deletes the old ones. It compares them with the runs
  and the warnings, so it does not matter who gave the answer, or how.
  """
  def settle do
    asks = from(q in Question, where: q.state == "open", select: q.run_id)
    failed = from(r in Run, where: r.state == "failed", select: r.id)
    waits = from(a in Attempt, where: a.state in ~w(starting working waits), select: a.id)
    alerts = from(a in Alert, where: is_nil(a.resolved_at), select: fragment("?::text", a.id))

    newer =
      from(r in Run,
        join: old in Run,
        on:
          r.number == old.number and fragment("lower(?) = lower(?)", r.repository, old.repository) and
            r.started_at > old.started_at,
        select: old.id
      )

    gone =
      for query <- [
            from(n in Notice, where: n.kind == "question" and n.run_id not in subquery(asks)),
            from(n in Notice,
              where:
                n.kind == "failed" and
                  (n.run_id not in subquery(failed) or n.run_id in subquery(newer))
            ),
            from(n in Notice,
              where:
                n.kind == "person" and not is_nil(n.subject) and
                  type(n.subject, :binary_id) not in subquery(waits)
            ),
            from(n in Notice, where: n.kind == "warning" and n.subject not in subquery(alerts))
          ],
          id <- Repo.all(from(n in query, where: is_nil(n.settled_at), select: n.id)),
          do: id

    old = DateTime.add(now(), -@kept, :day)

    {deleted, _} =
      Repo.delete_all(from(n in Notice, where: n.state == "done" and n.done_at < ^old))

    if deleted > 0, do: delete_messages(old)

    if gone != [], do: finish_all(from(n in Notice, where: n.id in ^gone), settled_at: now())
    if gone != [] or deleted > 0, do: broadcast()
    :ok
  end

  defp delete_messages(old) do
    used =
      from(n in Notice,
        where: n.message_id == parent_as(:message).id or n.answer_id == parent_as(:message).id
      )

    Repo.delete_all(
      from(m in Message, as: :message, where: m.next_at < ^old and not exists(used))
    )
  end

  defp now, do: DateTime.utc_now(:second)
end
