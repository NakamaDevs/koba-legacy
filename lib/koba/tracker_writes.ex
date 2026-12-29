defmodule Koba.TrackerWrites do
  @moduledoc """
  What Koba writes to the tracker of a ticket when work starts and ends. See issue 50.

  - At the start of a run, the owner of this Koba becomes an assignee, and the board gets "In Progress".
    Another assignee stays.
  - Work without a run counts too: a branch or a worktree with the number of the ticket, and a commit of the
    owner in it. Koba then does the same, one time.
  - When the owner stops a run and nothing is delivered, Koba takes back only the assignee that it added.
  - At the end of a complete run, the issue closes, the board gets "Done", and the board gets the release.
    The assignee stays, because it says who did the work.

  Each write is an entry of `Koba.Outbox.Queue`. So a tracker that does not answer does not stop the run: the
  entry waits, Koba tries again, and the page shows it. The entry is also the record of what Koba added.
  `tracker_writes: false` in `koba.json` turns all of this off for a repository.
  """

  alias Koba.{Config, Workspace}
  alias Koba.Outbox.{Queue, Sender, Write}

  @doc "If Koba writes to the tracker of this repository."
  def on?(repository) do
    Application.get_env(:koba, :tracker_writes, true) and
      Config.tracker_writes?(Workspace.config(), repository)
  end

  @doc "After the start of a run: the assignee and the status. A second start changes nothing."
  def started(run), do: safely(fn -> do_started(run) end)

  defp do_started(run) do
    if on?(run.repository) do
      assign(run.repository, run.number, run.id)
      status(run.repository, run.number, "In Progress", run.id)
      Sender.kick()
    end

    :ok
  end

  @doc "After a stop of the owner. Without a delivery, Koba takes back the assignee that it added."
  def stopped(run, delivered?), do: safely(fn -> do_stopped(run, delivered?) end)

  defp do_stopped(run, delivered?) do
    if on?(run.repository) and not delivered? do
      key = key(run.repository, run.number, "assign")

      case Queue.by_key(key) do
        %Write{state: "delivered", result: %{"added" => true}} ->
          add(run.repository, run.number, "unassign", %{}, run.id, true)

        # It did not go out, so there is nothing to take back.
        %Write{state: state} = write when state in ~w(pending claimed blocked) ->
          Queue.finish(write.id, "The owner stopped the run before Koba wrote the assignee.")

        _ ->
          :ok
      end

      Sender.kick()
    end

    :ok
  end

  @doc "After the last step of a complete run: the end of the issue, the status, and the release on the board."
  def finished(run), do: safely(fn -> do_finished(run) end)

  defp do_finished(run) do
    if on?(run.repository) do
      add(run.repository, run.number, "close", %{}, run.id, true)
      status(run.repository, run.number, "Done", run.id)

      if run.number =~ ~r/\A\d+\z/,
        do: add(run.repository, run.number, "release", %{"clone" => run.clone}, run.id, true)

      Sender.kick()
    end

    :ok
  end

  # An error here must never stop a run. The log has it.
  defp safely(step) do
    step.()
  rescue
    error ->
      require Logger
      Logger.warning("Koba could not queue a write to the tracker: #{Exception.message(error)}")
      :ok
  end

  @doc """
  The work that has no run: for each ticket with a branch or a worktree and a commit of the owner, the
  assignee and the status, one time. Gives the tickets that it added.
  """
  def detect do
    for {repository, work} <- Workspace.local_work(),
        name = Koba.Observer.known(repository),
        name != nil and on?(name),
        {number, items} <- work,
        Queue.by_key(key(name, number, "assign")) == nil,
        open?(name, number),
        Enum.any?(items, &own_commit?(name, &1)) do
      assign(name, number, nil)
      status(name, number, "In Progress", nil)
      {name, number}
    end
  end

  defp open?(repository, number) do
    number = if number =~ ~r/\A\d+\z/, do: String.to_integer(number), else: number
    Enum.any?(Koba.Observer.report(repository).tickets, &(&1.number == number))
  end

  # A commit on the branch that the default branch does not have, with the mail address of Git on this
  # computer.
  defp own_commit?(repository, %{"branch" => "" <> branch, "commits" => count}) when count > 0 do
    with {:ok, clone} <- Koba.Work.folder(repository),
         {mail, 0} <- git(clone, ~w(config user.email)),
         mail = String.trim(mail),
         true <- mail != "",
         {authors, 0} <- git(clone, ["log", "-#{min(count, 50)}", "--format=%ae", branch, "--"]) do
      mail in String.split(authors, "\n", trim: true)
    else
      _ -> false
    end
  end

  defp own_commit?(_repository, _work), do: false

  defp git(clone, arguments), do: Koba.Command.run(["git", "-C", clone | arguments], timeout: 30)

  @doc """
  Who else is an assignee of a ticket, from the last read of the tracker. The page says this before the start.
  The names of GitHub compare with the people of `koba.json`, and the first person is the owner.
  """
  def others(ticket) do
    owner = Koba.People.owner()

    mine =
      for name <- [owner["github"], owner["linear"], owner["name"]],
          name,
          do: String.downcase(name)

    names = Map.get(ticket, :assignees) || []

    cond do
      Map.get(ticket, :assigned) == :nobody -> []
      mine == [] and Map.get(ticket, :assigned) == :me -> names |> Enum.drop(1)
      true -> Enum.reject(names, &(String.downcase(&1) in mine))
    end
  end

  @doc "What Koba wrote or waits to write for a ticket, the oldest first, as lines for a page."
  def lines(repository, number) do
    for write <- Queue.of(repository, number), write.kind == "tracker" do
      %{
        id: write.id,
        action: write.action,
        text: text(write),
        state: write.state,
        reason: write.reason,
        at: write.delivered_at || write.updated_at
      }
    end
  end

  @doc "One sentence for an entry."
  def text(%Write{action: "assign", state: "delivered", result: %{"added" => true} = result}),
    do: "Koba added #{result["account"]} as an assignee." <> also(result)

  def text(%Write{action: "assign", state: "delivered", result: %{"note" => "" <> note}}),
    do: note

  def text(%Write{action: "assign", state: "delivered", result: result}),
    do: "#{result["account"] || "The owner"} was already an assignee." <> also(result)

  def text(%Write{action: "assign"}), do: "Koba adds the owner as an assignee."

  def text(%Write{action: "unassign", state: "delivered", result: %{"removed" => true}}),
    do: "Koba took back the assignee that it added."

  def text(%Write{action: "unassign"}), do: "Koba takes back the assignee that it added."

  def text(%Write{
        action: "status",
        payload: %{"status" => status},
        state: "delivered",
        result: %{"note" => "" <> note}
      }),
      do: "Status #{status}: #{note}"

  def text(%Write{action: "status", payload: %{"status" => status}, state: "delivered"}),
    do: "The status is #{status}."

  def text(%Write{action: "status", payload: %{"status" => status}}),
    do: "Koba sets the status #{status}."

  def text(%Write{action: "close", state: "delivered"}), do: "The issue is closed."
  def text(%Write{action: "close"}), do: "Koba closes the issue."

  def text(%Write{action: "release", state: "delivered", result: %{"release" => "" <> release}}),
    do: "The board has the release #{release}."

  def text(%Write{action: "release", state: "delivered", result: %{"note" => "" <> note}}),
    do: note

  def text(%Write{action: "release"}), do: "Koba writes the release on the board."
  def text(%Write{kind: "git", payload: payload}), do: "Koba pushes #{payload["reference"]}."
  def text(%Write{action: action}), do: action

  defp also(%{"others" => [_ | _] = others}), do: " #{Enum.join(others, ", ")} stays an assignee."
  defp also(_result), do: ""

  defp assign(repository, number, run_id) do
    key = key(repository, number, "assign")
    assign = Queue.by_key(key)
    back = Queue.by_key(key(repository, number, "unassign"))

    # After Koba took the assignee back, a new start adds it again. In each other case, the first entry stays.
    again? =
      match?(%Write{state: "ended"}, assign) or
        (match?(%Write{state: "delivered"}, assign) and match?(%Write{state: "delivered"}, back) and
           DateTime.compare(back.delivered_at, assign.delivered_at) != :lt)

    add(repository, number, "assign", %{}, run_id, again?)
  end

  defp status(repository, number, status, run_id) do
    action_key = "status:" <> String.downcase(String.replace(status, " ", "-"))

    Queue.add(%{
      key: key(repository, number, action_key),
      kind: "tracker",
      repository: repository,
      ticket: to_string(number),
      action: "status",
      payload: %{"status" => status},
      run_id: run_id,
      again: true
    })
  end

  defp add(repository, number, action, payload, run_id, again?) do
    Queue.add(%{
      key: key(repository, number, action),
      kind: "tracker",
      repository: repository,
      ticket: to_string(number),
      action: action,
      payload: payload,
      run_id: run_id,
      again: again?
    })
  end

  @doc "The stable key of a write for a ticket."
  def key(repository, number, action),
    do: "tracker:#{String.downcase(repository)}##{number}:#{action}"
end
