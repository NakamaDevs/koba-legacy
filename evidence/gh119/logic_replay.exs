# Run: elixir evidence/gh119/logic_replay.exs
#
# Synthetic design experiment. It is not Koba and does not call Koba.
# Assumptions: source sequence numbers are authentic and total per destination;
# receipt IDs are unique within an operation; UTC times use integer minutes;
# standing policy names the workspace, repository and allowed actions.
# A missing source cannot prove an empty brief. Observations expire after 10 minutes.
# A durable reservation survives restart and covers a destination across revisions.
# A real system needs atomic persistence, authenticated observations, conflict handling,
# policy enforcement, integration tests and human usability tests. This script proves none.
# The two repair paths and independent checks are synthetic, not a complete search.
# No owner read is needed to repair or finish. No production dispatch is performed.

ExUnit.start()

defmodule ReplayModel do
  # This intentionally wrong rule accepts the last arrival as current truth.
  def naive(receipts), do: receipts |> List.last() |> Map.fetch!(:revision)

  def destination(receipts) do
    by_id = Enum.group_by(receipts, & &1.id)

    cond do
      Enum.any?(by_id, fn {_, rows} -> length(Enum.uniq(rows)) > 1 end) -> :conflict
      true ->
        unique = receipts |> Enum.uniq() |> Enum.sort_by(& &1.seq)
        sequences = Enum.map(unique, & &1.seq)
        if length(Enum.uniq(sequences)) != length(sequences), do: :conflict, else: List.last(unique)
    end
  end

  def answer(question, answer) do
    if identity?(question, [:workspace, :id, :requirement]) and
         identity?(answer, [:workspace, :id, :requirement]) and Map.take(question, [:workspace, :id, :requirement]) ==
         Map.take(answer, [:workspace, :id, :requirement]) and question.state == :open do
      :accepted
    else
      :stale
    end
  end

  def evidence?(evidence, current) do
    identity?(evidence, [:workspace, :ticket, :requirement, :revision]) and
      identity?(current, [:workspace, :ticket, :requirement, :revision]) and
      Map.take(evidence, [:workspace, :ticket, :requirement, :revision]) ==
      Map.take(current, [:workspace, :ticket, :requirement, :revision])
  end

  defp identity?(value, keys) do
    Enum.all?(keys, fn key -> is_binary(value[key]) and value[key] != "" end)
  end

  def allowed?(policy, request) do
    identity?(policy, [:workspace, :repository]) and
      identity?(request, [:workspace, :repository]) and
      policy[:revoked] == false and policy.workspace == request.workspace and
      policy.repository == request.repository and request[:action] in (policy[:actions] || [])
  end

  # Two independent checks. Changing the shared source invalidates both.
  def begin_work do
    %{candidate: "A", passed: %{}, next: :verify, paths: MapSet.new(), escalations: 0}
  end

  def run(events) do
    Enum.reduce(events, begin_work(), fn
      {_hour, :read}, state -> state
      {_hour, signal}, state -> event(state, signal)
    end)
  end

  def event(state, {:passed, check, revision}) when check in [:package, :upload] do
    if revision == state.candidate do
      passed = Map.put(state.passed, check, revision)
      %{state | passed: passed, next: if(map_size(passed) == 2 and state.next == :verify, do: :complete, else: state.next)}
    else
      state
    end
  end

  def event(state, {:failed, check, revision}) do
    if revision == state.candidate,
      do: %{state | passed: Map.delete(state.passed, check), next: :repair},
      else: state
  end

  def event(state, {:candidate, revision}) do
    %{state | candidate: revision, passed: %{}, paths: MapSet.new(), next: :verify}
  end

  def event(state, {:path_exhausted, path}) when path in [:first, :second] do
    paths = MapSet.put(state.paths, path)
    if MapSet.size(paths) == 2 do
      %{state | paths: paths, next: :investigate}
    else
      %{state | paths: paths, next: :repair}
    end
  end

  # The diagnosis is an input. A model cannot infer an owner's decision from a retry count.
  def event(%{next: :investigate} = state, {:assessment, assessment}) do
    case assessment do
      {:wake, _condition} -> %{state | next: :waiting}
      :try_alternative -> %{state | next: :repair, paths: MapSet.new()}
      {:owner_only, question} when is_binary(question) ->
        if String.trim(question) == "",
          do: state,
          else: %{state | next: :human_choice, escalations: state.escalations + 1}
      _ -> state
    end
  end

  def event(state, {:assessment, _}), do: state

  def coverage(required, reads, now) do
    if required != [] and Enum.all?(required, fn source ->
         case reads[source] do
           %{at: at, ok: true} -> at <= now and now - at <= 10
           _ -> false
         end
       end), do: :current, else: :unknown
  end

  def reserve(saved, operation) do
    key = {operation[:workspace], operation[:destination]}
    cond do
      not identity?(operation, [:workspace, :destination, :revision, :id]) -> {:invalid, saved}
      Map.has_key?(saved, key) -> {:hold, saved}
      true -> {:start, Map.put(saved, key, operation)}
    end
  end
end

defmodule ReplayTest do
  use ExUnit.Case, async: true
  alias ReplayModel, as: M

  test "late receipt does not undo a newer rollback" do
    deploy = %{id: "deploy", seq: 1, revision: "B"}
    rollback = %{id: "rollback", seq: 2, revision: "A"}
    arrivals = [rollback, deploy]
    assert M.naive(arrivals) == "B"
    assert M.destination(arrivals).revision == "A"
    assert M.destination(Enum.reverse(arrivals)).revision == "A"
  end

  test "duplicate receipts are harmless, but a changed duplicate conflicts" do
    receipt = %{id: "one", seq: 1, revision: "A"}
    assert M.destination([receipt, receipt]) == receipt
    assert M.destination([receipt, %{receipt | revision: "B"}]) == :conflict
    assert M.destination([receipt, %{id: "two", seq: 1, revision: "B"}]) == :conflict
  end

  test "a changed requirement rejects a late answer" do
    current = %{workspace: "W1", id: "question", requirement: "R2", state: :open}
    answer = %{workspace: "W1", id: "question", requirement: "R1"}
    assert M.answer(current, answer) == :stale
    assert M.answer(current, %{answer | requirement: "R2"}) == :accepted
    assert M.answer(%{current | state: :closed}, %{answer | requirement: "R2"}) == :stale
  end

  test "the same ticket in another workspace cannot reuse proof" do
    original = %{workspace: "W1", ticket: "repo#41", requirement: "R1", revision: "A"}
    assert M.evidence?(original, original)
    refute M.evidence?(original, %{original | workspace: "W2"})
    refute M.evidence?(original, %{original | requirement: "R2"})
    refute M.evidence?(original, %{original | revision: "B"})
  end

  test "missing, stale, failed and future source reads cannot prove an empty brief" do
    sources = [:tracker, :node]
    reads = %{tracker: %{ok: true, at: 100}, node: %{ok: true, at: 95}}
    assert M.coverage(sources, reads, 105) == :current
    assert M.coverage(sources, Map.delete(reads, :node), 105) == :unknown
    assert M.coverage(sources, reads, 106) == :unknown
    assert M.coverage(sources, put_in(reads.node.ok, false), 105) == :unknown
    assert M.coverage(sources, reads, 99) == :unknown
  end

  test "restart retains the unknown effect across changed revisions" do
    operation = %{workspace: "W1", destination: "server", revision: "A", id: "op1"}
    assert {:start, durable} = M.reserve(%{}, operation)
    # A restart restores the durable map. A lost reply is not an empty reservation.
    restored = durable
    assert {:hold, ^restored} = M.reserve(restored, %{operation | revision: "B", id: "op2"})
    assert {:start, _} = M.reserve(restored, %{operation | workspace: "W2", id: "op3"})
  end

  test "reordering every distinct receipt preserves the observed destination" do
    events = [%{id: "one", seq: 1, revision: "A"}, %{id: "two", seq: 2, revision: "B"},
              %{id: "three", seq: 3, revision: "A"}]
    for a <- events, b <- events -- [a], c <- events -- [a, b] do
      assert M.destination([a, b, c]).id == "three"
    end
  end
end

defmodule AutonomyTest do
  use ExUnit.Case, async: true
  alias ReplayModel, as: M

  test "identity and source coverage must be present" do
    refute M.evidence?(%{}, %{})
    assert M.coverage([], %{}, 100) == :unknown
    assert M.answer(%{state: :open}, %{}) == :stale
    assert M.reserve(%{}, %{workspace: "W1"}) == {:invalid, %{}}
  end

  test "standing policy applies until revoked" do
    policy = %{workspace: "W1", repository: "repo", actions: [:check, :repair], revoked: false}
    request = %{workspace: "W1", repository: "repo", action: :repair}
    assert M.allowed?(policy, request)
    refute M.allowed?(%{policy | revoked: true}, request)
    assert M.allowed?(%{policy | revoked: false}, request)
    refute M.allowed?(policy, %{request | repository: "other"})
    refute M.allowed?(policy, %{request | workspace: "W2"})
  end

  test "failed verification triggers repair while independent work continues" do
    state = M.begin_work()
    state = M.event(state, {:passed, :package, "A"})
    state = M.event(state, {:failed, :upload, "A"})
    assert state.next == :repair
    assert state.passed == %{package: "A"}
    assert M.event(state, {:passed, :upload, "A"}).next == :repair
    state = M.event(state, {:candidate, "B"})
    assert state.passed == %{}
    assert state.next == :verify
    state = M.event(state, {:passed, :package, "B"})
    state = M.event(state, {:passed, :upload, "B"})
    assert state.next == :complete
    assert state.escalations == 0
  end

  test "parallel results can arrive in either order and stale results cannot finish" do
    for results <- [[{:passed, :package, "A"}, {:passed, :upload, "A"}],
                    [{:passed, :upload, "A"}, {:passed, :package, "A"}]] do
      assert Enum.reduce(results, M.begin_work(), &M.event(&2, &1)).next == :complete
    end
    changed = M.begin_work() |> M.event({:candidate, "B"})
    assert M.event(changed, {:passed, :upload, "A"}).passed == %{}
    failed = M.begin_work() |> M.event({:passed, :upload, "A"}) |> M.event({:failed, :upload, "A"})
    assert failed.passed == %{}
    assert failed.next == :repair
  end

  test "exhausted repairs do not imply an owner decision" do
    state = M.begin_work() |> M.event({:failed, :upload, "A"})
    state = M.event(state, {:path_exhausted, :first})
    assert state.next == :repair
    state = M.event(state, {:path_exhausted, :second})
    assert state.next == :investigate
    assert state.escalations == 0
    assert M.event(state, {:assessment, {:wake, :provider_reset}}).next == :waiting
    assert M.event(state, {:assessment, :try_alternative}).next == :repair
    assert M.event(state, {:assessment, :no_diagnosis}).escalations == 0
    assert M.event(state, {:candidate, "B"}).paths == MapSet.new()
  end

  test "only a specific indispensable choice can interrupt once" do
    choice = {:assessment, {:owner_only, "Which retention rule applies?"}}
    state = M.begin_work() |> M.event({:failed, :upload, "A"})
    assert M.event(state, choice).escalations == 0
    state = state |> M.event({:path_exhausted, :first}) |> M.event({:path_exhausted, :second})
    assert M.event(state, {:assessment, {:owner_only, ""}}).escalations == 0
    asked = M.event(state, choice)
    assert asked.next == :human_choice
    assert asked.escalations == 1
    assert M.event(asked, choice) == asked
  end

  test "no reader or daily renewal is needed through hour 48" do
    work = [
      {0, {:failed, :upload, "A"}},
      {3, {:candidate, "B"}},
      {24, {:passed, :package, "B"}},
      {48, {:passed, :upload, "B"}}
    ]

    reads = for h <- 0..48, do: {h, :read}
    none = M.run(work)
    assert none == M.run(Enum.sort_by(work ++ reads, &elem(&1, 0)))
    assert %{next: :complete, escalations: 0} = none
  end
end
