defmodule Koba.Delivery.Quality do
  @moduledoc """
  The effect of fewer approvals of a person, for each week: the time that tickets waited for a person, the faults
  after a release, and the reverts. Koba only measures and proposes. It never changes a gate by itself.

  A week without data has nil, and the page says "no data". It is not 0.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Command, ReleaseHistory, Repo, Workspace}
  alias Koba.Delivery.Fault
  alias Koba.ReleaseHistory.Release
  alias Koba.Work.{Attempt, Question, Run}
  alias Koba.Workspace.Local

  @weeks 8
  # A ticket with one of these labels is a fault of a release.
  @labels ~w(regression fault)

  ## The faults

  @doc "Saves a fault from the form of the page or from a program. `cause` is the number of a ticket, or empty."
  def add_fault(fields) do
    text = String.trim(to_string(fields["text"] || ""))
    repository = String.trim(to_string(fields["repository"] || ""))

    cond do
      repository == "" -> {:error, "Select the repository of the fault"}
      text == "" -> {:error, "Write what the fault is"}
      String.length(text) > 2_000 -> {:error, "The text of the fault is too long"}
      true -> {:ok, insert(repository, text, fields, "form", nil, DateTime.utc_now(:second))}
    end
  end

  defp insert(repository, text, fields, source, reference, found_at) do
    row = %Fault{
      repository: repository,
      version: presence(fields["version"]),
      text: text,
      cause: fields["cause"] |> presence() |> number(),
      source: source,
      reference: reference,
      found_at: found_at
    }

    fault = Repo.insert!(row, on_conflict: :nothing)
    Phoenix.PubSub.broadcast(Koba.PubSub, "release_history", :releases_read)
    fault
  end

  defp presence(nil), do: nil

  defp presence(text) do
    case String.trim(to_string(text)) do
      "" -> nil
      text -> text
    end
  end

  defp number(nil), do: nil
  defp number(text), do: text |> String.trim_leading("#") |> String.upcase()

  @doc "Removes a fault that a person added by mistake."
  def remove_fault(id) do
    Repo.delete_all(from(f in Fault, where: f.id == ^id))
    :ok
  end

  @doc "The newest faults."
  def faults(limit \\ 50),
    do: Repo.all(from(f in Fault, order_by: [desc: f.found_at, desc: f.id], limit: ^limit))

  @doc """
  Looks for faults that the data already shows: a revert of a released commit, and a ticket of a release with the
  label `regression` or `fault`. Each one counts one time.
  """
  def observe do
    known =
      Repo.all(
        from(f in Fault,
          where: not is_nil(f.reference),
          select: {f.repository, f.source, f.reference}
        )
      )
      |> MapSet.new(fn {repository, source, reference} ->
        {String.downcase(repository), source, reference}
      end)

    releases = Repo.all(from(r in Release, where: r.source != "waits"))
    config = Workspace.config()
    teams = config["linear"]["teams"] || []

    for {repository, rows} <- Enum.group_by(releases, & &1.repository) do
      key = String.downcase(repository)
      labelled(repository, rows, key, known)
      folder = Workspace.clone(repository)
      if folder, do: reverts(repository, folder, rows, key, known, teams, config)
    end

    :ok
  end

  defp labelled(repository, rows, key, known) do
    for row <- rows,
        ticket <- row.tickets,
        Enum.any?(ticket["labels"] || [], &(String.downcase(&1) in @labels)),
        not MapSet.member?(known, {key, "ticket", ticket["number"]}),
        uniq: true do
      text = "Ticket #{ticket["number"]} has a label for a fault: #{ticket["title"]}"

      insert(
        repository,
        text,
        %{"version" => row.tag},
        "ticket",
        ticket["number"],
        row.published_at
      )
    end
  end

  defp reverts(repository, folder, rows, key, known, teams, config) do
    branch = Workspace.default_branch(repository, folder, config)

    arguments =
      ["log", "refs/remotes/origin/#{branch}", "--since=#{@weeks * 7} days ago", "-E"] ++
        ["--grep=^This reverts commit [0-9a-f]{7,64}", "--format=%H%x1f%cI%x1f%s%x1f%b%x1e"]

    with {text, 0} <- git(folder, arguments) do
      for record <- String.split(text, "\x1e"),
          [_sha, at, subject, body] <- [String.split(String.trim_leading(record), "\x1f")],
          [_, reverted] <- [Regex.run(~r/This reverts commit ([0-9a-f]{7,64})/, body)],
          not MapSet.member?(known, {key, "commit", reverted}),
          # Only a change that a release had is a fault of a release.
          release = released(folder, reverted, rows) do
        cause = folder |> message(reverted) |> Local.tickets(teams) |> List.first()
        {:ok, found_at, _} = DateTime.from_iso8601(at)

        insert(
          repository,
          subject,
          %{"version" => release.tag, "cause" => cause},
          "commit",
          reverted,
          DateTime.truncate(found_at, :second)
        )
      end
    end
  end

  defp released(folder, commit, rows) do
    rows
    |> Enum.filter(& &1.commit)
    |> Enum.sort_by(& &1.published_at, DateTime)
    |> Enum.find(&match?({_, 0}, git(folder, ["merge-base", "--is-ancestor", commit, &1.commit])))
  end

  defp message(folder, commit) do
    case git(folder, ["show", "-s", "--format=%s%n%b", commit]) do
      {text, 0} -> text
      _ -> ""
    end
  end

  defp git(folder, arguments),
    do: Command.run(["git", "--no-optional-locks", "-C", folder | arguments], timeout: 60)

  ## The weeks

  @doc """
  The last weeks, the newest first. Each one has `week` (its Monday), `waited` in seconds, `tickets`, `faults`,
  `reverts`, and `releases`. A value is nil when the week has no data for it.
  """
  def weeks(count \\ @weeks) do
    today = ReleaseHistory.local_date(DateTime.utc_now())
    first = today |> Date.beginning_of_week() |> Date.add(-7 * (count - 1))
    since = DateTime.new!(Date.add(first, -1), ~T[00:00:00])

    waits = waits(since)
    faults = Repo.all(from(f in Fault, where: f.found_at >= ^since))

    releases =
      Repo.all(from(r in Release, where: r.source != "waits" and r.published_at >= ^since))

    for index <- (count - 1)..0//-1 do
      week = Date.add(first, 7 * index)
      in_week? = fn time -> time && week(time) == week end
      waited = for {ticket, time, seconds} <- waits, in_week?.(time), do: {ticket, seconds}
      found = Enum.filter(faults, &in_week?.(&1.found_at))
      released = Enum.count(releases, &in_week?.(&1.published_at))
      data? = released > 0 or found != []

      %{
        week: week,
        waited: if(waited != [], do: waited |> Enum.map(&elem(&1, 1)) |> Enum.sum()),
        tickets: waited |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> length(),
        faults: if(data?, do: Enum.count(found, &(&1.source != "commit"))),
        reverts: if(data?, do: Enum.count(found, &(&1.source == "commit"))),
        releases: released
      }
    end
  end

  defp week(time), do: time |> ReleaseHistory.local_date() |> Date.beginning_of_week()

  # `{ticket, the end of the wait, seconds}` for each time that a ticket waited for a person. Two questions at the
  # same time are one wait, and two waits of one ticket are two entries, so a week shows their sum.
  defp waits(since) do
    now = DateTime.utc_now(:second)

    asked =
      Repo.all(
        from(q in Question,
          where: not is_nil(q.asked_at) and (is_nil(q.closed_at) or q.closed_at >= ^since),
          select: {q.repository, q.number, q.asked_at, q.closed_at}
        )
      )

    # An attempt that waits for another person, for example for an approval of a pull request.
    other =
      Repo.all(
        from(a in Attempt,
          join: r in Run,
          on: r.id == a.run_id,
          where: a.state == "waits" and a.kind != "owner" and is_nil(a.finished_at),
          where: is_nil(r.finished_at),
          select: {r.repository, r.number, a.started_at, nil}
        )
      )

    (asked ++ other)
    |> Enum.group_by(
      fn {repository, number, _, _} -> {String.downcase(repository || ""), number} end,
      fn {_, _, from, to} -> {from, to || now} end
    )
    |> Enum.flat_map(fn {ticket, spans} ->
      for {from, to} <- join(spans), do: {ticket, to, max(DateTime.diff(to, from), 0)}
    end)
  end

  # The spans of time without the parts that two of them share.
  defp join(spans) do
    spans
    |> Enum.sort_by(&elem(&1, 0), DateTime)
    |> Enum.reduce([], fn
      {from, to}, [{start, stop} | rest] ->
        if DateTime.compare(from, stop) == :gt,
          do: [{from, to}, {start, stop} | rest],
          else: [{start, Enum.max([stop, to], DateTime)} | rest]

      span, [] ->
        [span]
    end)
  end

  @doc """
  A proposal for a stricter gate when the faults go up, or nil. It is only a text: the owner decides, and Koba never
  makes a gate weaker or stricter by itself.
  """
  def proposal(weeks \\ weeks()) do
    count = fn rows -> rows |> Enum.map(&((&1.faults || 0) + (&1.reverts || 0))) |> Enum.sum() end
    {new, old} = weeks |> Enum.take(4) |> Enum.split(2)
    {now, before} = {count.(new), count.(old)}

    if now > before and now > 0 do
      "Faults went up: #{now} in the last two weeks, and #{before} in the two weeks before. " <>
        "Think about a stricter gate for the repositories of these faults: a test of the owner in step 15, " <>
        "an approval for each pull request in .nakama/delivery.json, or the release by hand in place of the " <>
        "automatic mode. Koba changes no gate by itself."
    end
  end

  @doc "A time as hours and minutes, such as `3 h 20 min`."
  def duration(nil), do: "no data"

  def duration(seconds) do
    {hours, minutes} = {div(seconds, 3600), div(rem(seconds, 3600), 60)}
    if hours > 0, do: "#{hours} h #{minutes} min", else: "#{minutes} min"
  end
end
