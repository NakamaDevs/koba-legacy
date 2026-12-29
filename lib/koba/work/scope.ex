defmodule Koba.Work.Scope do
  @moduledoc """
  The criteria of a ticket during its run: the list at the start, what a step left out, which ones wait for
  the release, and what is open at the end. See `docs/specs/k90-one-true-state.md`.

  A list comes from `Koba.Tickets.Criteria`, and never from the words of an agent or of the owner. A run from
  before K55 has no list, so `criteria` is nil.
  """

  alias Koba.{Trackers, Work, Workspace}
  alias Koba.Tickets.Criteria
  alias Koba.Work.Attempts

  @later "It came after the start"
  @old "This run has no proof for each criterion"
  @no_test "No test, task, or answer of the owner proves it"
  @no_look "It needs the released system, and step 19 has no proof of it"

  @doc """
  What is open at the end of a run, each one with its reason. A run from before K55 has no proofs, so it is
  each criterion of the ticket as Koba last read it.
  """
  def open(%{left_open: open}, _ticket) when is_list(open), do: open

  def open(_run, ticket) do
    criteria = ticket.criteria || []
    criteria = if criteria == [], do: [%{"text" => "The criteria of the ticket"}], else: criteria
    for c <- criteria, do: %{"id" => c["id"], "text" => c["text"], "reason" => @old}
  end

  @doc "Reads the ticket, and gives its text parts. A test gives its own function."
  def ticket(run) do
    read = Application.get_env(:koba, :read_ticket, &Trackers.ticket/3)
    read.(run.repository, run.number, Workspace.config())
  end

  @doc """
  Saves the list before step 2, or before the first step when the owner starts at a later one. "Check again"
  comes back to step 2, so the owner can change the ticket. An older run gets no list in its middle.
  """
  def start(%{mode: "steps"} = run, step, attempts) do
    if step == 2 or (step > 2 and run.criteria == nil and attempts == []),
      do: Work.save(run, criteria: read(run)),
      else: run
  end

  def start(run, _step, _attempts), do: run

  defp read(run) do
    case ticket(run) do
      {:ok, ticket} ->
        Criteria.list(ticket.body)

      {:error, reason} ->
        [%{"problem" => "Koba could not read the ticket: #{Koba.Tasks.message(reason)}"}]
    end
  end

  @doc "The criteria of a run. Triage writes them when the ticket has none."
  def criteria(%{criteria: []}, attempts) do
    for %{"text" => text} = criterion <- part(attempts, 2),
        do: %{"id" => criterion["id"], "text" => text}
  end

  def criteria(run, _attempts), do: run.criteria || []

  @doc """
  What the last good step 2 or 3 left out: `{step, again?, items}`, or nil. Each item has a `"reason"`. A
  second try can only help when `again?` is true.
  """
  def gaps(%{criteria: nil}, _attempts), do: nil

  def gaps(run, attempts) do
    valid = Attempts.valid(attempts)

    cond do
      good?(valid[3]) -> at_three(run, attempts)
      good?(valid[2]) -> at_two(run, attempts)
      true -> nil
    end
  end

  defp good?(attempt),
    do: match?(%{handoff: %{}, state: state} when state in ~w(done nothing_to_do), attempt)

  defp at_two(%{criteria: [%{"problem" => problem} | _]}, _attempts),
    do: {2, true, [%{"text" => "The criteria of the ticket", "reason" => problem}]}

  defp at_two(run, attempts) do
    criteria = criteria(run, attempts)
    answers = answers(attempts)
    left = Enum.reject(criteria, &answers[&1["id"]])

    never =
      for c <- criteria,
          {"not possible", reason} <- [answers[c["id"]]],
          do: Map.put(c, "reason", reason)

    cond do
      length(criteria) > Criteria.most() ->
        reason =
          "The ticket has #{length(criteria)} criteria, and #{Criteria.most()} is the limit"

        {2, false, [%{"text" => "The criteria of the ticket", "reason" => reason}]}

      criteria == [] ->
        reason = "The ticket has no criteria, and Triage wrote none"
        {2, true, [%{"text" => "The criteria of the ticket", "reason" => reason}]}

      left != [] ->
        {2, true, Enum.map(left, &Map.put(&1, "reason", "Triage did not name it")) ++ never}

      never != [] ->
        {2, false, never}

      true ->
        nil
    end
  end

  defp at_three(run, attempts) do
    covered = for c <- part(attempts, 3), id <- c["covers"] || [], into: MapSet.new(), do: id

    case Enum.reject(criteria(run, attempts), &(&1["id"] == nil or &1["id"] in covered)) do
      [] ->
        nil

      left ->
        {3, true, Enum.map(left, &Map.put(&1, "reason", "No criterion of the spec covers it"))}
    end
  end

  # What Triage says about each criterion: when a proof is possible, and why not now.
  defp answers(attempts),
    do: Map.new(part(attempts, 2), &{&1["id"], {&1["when"], &1["reason"]}})

  defp part(attempts, step), do: (Attempts.handoffs(attempts)[step] || %{})["criteria"] || []

  @doc "The criteria of the ticket that only the released system can prove."
  def after_release(run, attempts) do
    answers = answers(attempts)
    Enum.filter(criteria(run, attempts), &match?({"after the release", _}, answers[&1["id"]]))
  end

  @doc "If a criterion of the spec waits for the release: it covers only such criteria of the ticket."
  def waits?(criterion, after_release) do
    ids = Enum.map(after_release, & &1["id"])
    covers = criterion["covers"] || []
    covers != [] and Enum.all?(covers, &(&1 in ids))
  end

  @doc """
  Saves the proof of each criterion and what is open, with the reason. It reads the ticket again. When this
  read fails, the list of the start counts. Gives the run and a text about a failed read, or nil.
  """
  def finish(%{criteria: nil} = run, _attempts), do: {run, nil}

  def finish(run, attempts) do
    start = criteria(run, attempts)

    {still, later, problem} =
      case ticket(run) do
        {:ok, ticket} ->
          now = Criteria.list(ticket.body)
          # The criteria of Triage are not in the text of the ticket.
          still = if run.criteria == [], do: start, else: Criteria.still(start, now)
          {still, Criteria.later(start, now), nil}

        {:error, reason} ->
          {start, [],
           "Koba could not read the ticket again (#{Koba.Tasks.message(reason)}), so the criteria of the " <>
             "start count."}
      end

    proofs = proofs(still, attempts)
    waits = run |> after_release(attempts) |> MapSet.new(& &1["id"])

    open =
      for criterion <- still, not is_map_key(proofs, criterion["id"]) do
        reason =
          criterion["problem"] || if(criterion["id"] in waits, do: @no_look, else: @no_test)

        %{
          "id" => criterion["id"],
          "text" => criterion["text"] || "The criteria of the ticket",
          "reason" => reason
        }
      end

    later = for c <- later, do: %{"id" => nil, "text" => c["text"], "reason" => @later}
    {Work.save(run, proofs: proofs, left_open: open ++ later), problem}
  end

  # The check before a push or a release accepted a proof for each criterion of the spec. For the released
  # system, it is what step 19 saw.
  defp proofs(criteria, attempts) do
    accepted = accepted(attempts)
    spec = part(attempts, 3)
    waits = MapSet.new(for {id, {"after the release", _}} <- answers(attempts), do: id)
    seen = seen(attempts)

    for %{"id" => id} <- criteria, id != nil, reduce: %{} do
      proofs ->
        covers = for c <- spec, id in (c["covers"] || []), do: c["id"]

        proof =
          if id in waits do
            seen[id] || all(covers, seen)
          else
            # A criterion that also covers a later one can have its proof only in step 19.
            all(covers, Map.merge(seen, accepted))
          end

        if proof, do: Map.put(proofs, id, proof), else: proofs
    end
  end

  defp all([], _proofs), do: nil

  defp all(ids, proofs) do
    found = Enum.map(ids, &proofs[&1])
    if Enum.all?(found), do: found |> Enum.uniq() |> Enum.join("; ")
  end

  defp accepted(attempts) do
    tested? = match?(%{"result" => "done"}, Attempts.handoffs(attempts)[15])
    owner = for %{"owner" => true, "id" => id} <- part(attempts, 3), do: id

    acts =
      for {step, %{state: "done", proof: %{"conditions" => conditions}}} <-
            Attempts.valid(attempts),
          step in [12, 16, 17],
          condition <- conditions,
          condition["ok"] == true,
          do: condition

    tests =
      for %{"name" => "criteria", "evidence" => proofs} <- acts,
          %{"criterion" => id, "evidence" => proof} <- proofs,
          # Before step 15, this is only a promise.
          id not in owner,
          do: {id, proof}

    by_hand =
      for %{"name" => "results", "evidence" => proofs} <- acts,
          "" <> text <- proofs,
          [id, _] <- [String.split(text, ": ", parts: 2)],
          do: {id, "The owner accepted what the agent checked"}

    results = if tested?, do: Enum.map(owner, &{&1, "The owner tested it"}), else: []
    Map.new(tests ++ by_hand ++ results)
  end

  defp seen(attempts) do
    evidence = (Attempts.handoffs(attempts)[19] || %{})["evidence"] || []

    for %{"criterion" => "" <> id} = item <- evidence,
        proof = item["checked"] || item["command"] || item["test"],
        into: %{},
        do: {id, "Step 19 on the real system: #{proof}"}
  end

  ## What the agent of a step reads

  @doc "The criteria of the ticket for the message of a step, or nil."
  def words(run, step, attempts) when step in [2, 3, 7, 11, 19] do
    criteria = criteria(run, attempts)
    after_release = after_release(run, attempts)

    cond do
      run.criteria == nil or match?([%{"problem" => _} | _], run.criteria) -> nil
      step == 2 and run.criteria == [] -> "#{none()}#{again(run, step, attempts)}"
      step == 19 and after_release == [] -> nil
      step == 19 -> "#{about(19)}\n#{lines(after_release)}"
      criteria == [] or length(criteria) > Criteria.most() -> nil
      true -> "#{about(step)}\n#{lines(criteria)}#{again(run, step, attempts)}"
    end
  end

  def words(_run, _step, _attempts), do: nil

  defp lines(criteria), do: Enum.map_join(criteria, "\n", &"- #{&1["id"]}: #{&1["text"]}")

  defp none do
    "The ticket has no criteria. Write them from its goal, as `criteria`, each one with an id such as G1, a " <>
      "text, and when a proof is possible."
  end

  defp about(2) do
    "A program of Koba took these criteria from the ticket. Give an answer for each one in `criteria`: its id, " <>
      "and when a proof is possible. This run covers all of them. No words of the owner in this message make " <>
      "the scope smaller, and you do not propose to split the ticket."
  end

  defp about(3) do
    "The criteria of the ticket. Each one needs a criterion of the spec that names its id in `covers`:"
  end

  defp about(19) do
    "Only the released system can prove these criteria of the ticket. For each one that you saw there, give " <>
      "`evidence` with its id as `criterion`, and with `checked`. Without this, the ticket stays open:"
  end

  defp about(_step),
    do:
      "The criteria of the ticket. The change must make all of them true, also the ones that need the release:"

  defp again(run, step, attempts) do
    case gaps(run, attempts) do
      {^step, true, items} ->
        "\n\nThe last session of this step left something out. Correct exactly this:\n" <>
          Enum.map_join(items, "\n", &"- #{&1["id"]} #{&1["text"]}: #{&1["reason"]}")

      _ ->
        ""
    end
  end
end
