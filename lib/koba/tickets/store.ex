defmodule Koba.Tickets.Store do
  @moduledoc "Saves and reads findings through the ticket agents."

  alias Jido.AgentServer
  alias Koba.Tickets.{Activity, Criteria, Finding, Issue, Ticket, TicketAgent}

  # A save makes many small writes. Jido waits 5 seconds for all of them by default, and then the caller exits.
  # A busy computer can need more. Each write has its own limit in Jido, and its error comes back as an answer.
  @wait :timer.seconds(40)

  @spec observe(String.t(), Issue.t(), Finding.t()) :: :ok | {:error, term()}
  def observe(repository, %Issue{} = issue, %Finding{} = finding),
    do: save(repository, issue.number, dump(issue, finding))

  @doc "The seconds that a save waits for an answer of the agent."
  def wait_seconds, do: div(@wait, 1000)

  @doc "Saves the map from `dump/2`. `Koba.Tickets.Activity` remembers each failure, and the answer stays the same."
  def save(repository, number, ticket, wait \\ @wait) do
    case save_once(repository, number, ticket, wait) do
      {:error, reason} = answer ->
        # A write that the database refused in a turn leaves the agent faulted. Jido then refuses each turn
        # until a repair. The repair reads the saved state again, and one more save follows. See K110.
        if faulted?(reason) and repair(repository, number) == :ok,
          do: save_once(repository, number, ticket, wait),
          else: answer

      answer ->
        answer
    end
  end

  defp save_once(repository, number, ticket, wait) do
    place = %{repository: repository, number: number}
    observed = fn -> TicketAgent.observed_signal(%{ticket: ticket}) end

    with {:ok, server} <- watch(place, :not_started, fn -> start(repository, number, wait) end),
         {:ok, signal} <- watch(place, :refused, observed) do
      place = Map.put(place, :signal_id, signal.id)
      watch(place, :other, fn -> turn(server, signal, wait) end)
    end
  end

  @doc "True when an error says that the agent of a ticket needs a repair of Jido, bare or inside another error."
  def faulted?(:reconciliation_required), do: true
  def faulted?({:error, reason}), do: faulted?(reason)
  def faulted?({:not_committed, %{error: error}}), do: faulted?(error)
  def faulted?({_name, :reconciliation_required}), do: true
  def faulted?({_name, _number, reason}), do: faulted?(reason)
  def faulted?(%{reason: reason}), do: faulted?(reason)
  def faulted?(%{details: %{reason: reason}}), do: faulted?(reason)
  def faulted?(_other), do: false

  @doc "Asks Jido to repair the agent of a ticket. `:ok` when the agent can take a turn again."
  def repair(repository, number) do
    with {:ok, address} <- Jido.agent_address(Koba.Jido, id(repository, number)),
         {:ok, _pid} <- Jido.reconcile_agent(Koba.Jido, address) do
      :ok
    else
      # Another caller repaired it in the meantime.
      {:error, :reconciliation_not_required} -> :ok
      {:error, {:already_started, _pid}} -> :ok
      {:error, reason} -> {:error, reason}
      other -> {:error, other}
    end
  catch
    _class, reason -> {:error, reason}
  end

  defp start(repository, number, wait) do
    with {:ok, address} <- Jido.agent_address(Koba.Jido, id(repository, number)),
         :ok <- ensure_created(address),
         {:ok, server} <- Jido.activate_agent(Koba.Jido, address),
         :ok <- AgentServer.await_ready(server, wait),
         do: {:ok, server}
  end

  defp turn(server, signal, wait) do
    case AgentServer.call(server, signal, wait) do
      {:ok, %{status: :committed}} -> :ok
      {:ok, turn} -> {:error, {:not_committed, turn}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc false
  # Remembers the failure of one step, also a crash, and changes nothing for the caller. `kind` is the reason of
  # the step. An error can have the text of the ticket, so only its type and its code go on.
  def watch(place, kind, step) do
    case step.() do
      {:error, reason} = answer ->
        remember(place, kind, reason)
        answer

      answer ->
        answer
    end
  catch
    class, reason ->
      remember(place, kind, reason)
      :erlang.raise(class, reason, __STACKTRACE__)
  end

  defp remember(place, kind, {:not_committed, turn}) do
    kind = if Jido.Error.type(turn.error) == :validation_error, do: :refused, else: kind
    fail(Map.put(place, :turn_id, turn.turn_id), kind, turn.error)
  end

  # Only the call of the turn ends this way, after the full wait of Koba.
  defp remember(place, :other, {:timeout, _call}), do: fail(place, :no_answer, %{type: :timeout})

  # Jido has shorter limits of its own, for example 5 seconds to find the agent.
  defp remember(place, _kind, {:timeout, _call}), do: fail(place, :late, %{type: :timeout})

  defp remember(place, _kind, reason) when reason in [:timeout, :activation_timeout],
    do: fail(place, :late, %{type: :timeout})

  defp remember(place, kind, error), do: fail(place, kind, error)

  defp fail(place, kind, error) do
    names = %{kind: kind, type: Jido.Error.type(error), code: Jido.Error.code(error)}
    Activity.failed(Map.merge(place, names))
  end

  @spec fetch(String.t(), pos_integer() | String.t()) :: {:ok, Ticket.t()} | {:error, term()}
  def fetch(repository, number) do
    case Jido.Persistence.load_agent_with_revision(
           Koba.Jido,
           TicketAgent,
           id(repository, number)
         ) do
      {:ok, %{state: %{ticket: ticket}}, _revision} when ticket != %{} -> {:ok, load(ticket)}
      {:ok, _agent, _revision} -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp ensure_created(address) do
    case Jido.create_agent(Koba.Jido, address, TicketAgent) do
      {:ok, _address} -> :ok
      {:error, :conflict} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp id(repository, number), do: Activity.agent(repository, number)

  @doc "A ticket as a map with JSON values."
  def dump(issue, finding) do
    %{
      "number" => issue.number,
      "aliases" => issue.aliases,
      "links" => issue.links,
      "parts" => parts(issue.body),
      "labels" => issue.labels,
      "project" => issue.project,
      "criteria" => Criteria.list(issue.body),
      "title" => issue.title,
      "url" => issue.url,
      "board_status" => issue.board_status,
      "assigned" => issue.assigned && Atom.to_string(issue.assigned),
      "assignees" => issue.assignees,
      "author" => issue.author,
      "author_kind" => issue.author_kind && Atom.to_string(issue.author_kind),
      "omitted" => issue.omitted,
      "priority" => issue.priority,
      "cycle" => issue.cycle,
      "due" => issue.due,
      "updated_at" => issue.updated_at && DateTime.to_iso8601(issue.updated_at),
      "state" => Atom.to_string(finding.state),
      "rule" => finding.rule,
      "quote" => finding.quote,
      "source_url" => finding.source_url,
      "since" => finding.since && DateTime.to_iso8601(finding.since),
      "waiting_for" => finding.waiting_for && Atom.to_string(finding.waiting_for),
      "missing_releases" => finding.missing_releases
    }
  end

  # The line "Parts: apps/web, apps/api" names the parts of the repository that a ticket changes.
  defp parts(body) do
    for [names] <- Regex.scan(~r/^Parts:(.*)$/m, body || "", capture: :all_but_first),
        name <- String.split(names, ","),
        name = name |> String.trim() |> String.trim_trailing("/"),
        name != "",
        uniq: true,
        do: name
  end

  def load(map) do
    %Ticket{
      number: map["number"],
      aliases: map["aliases"] || [],
      links: map["links"] || [],
      parts: map["parts"] || [],
      labels: map["labels"] || [],
      project: map["project"],
      criteria: map["criteria"],
      title: map["title"],
      url: map["url"],
      board_status: map["board_status"],
      assigned: map["assigned"] && known(map["assigned"], [:me, :other, :nobody]),
      assignees: map["assignees"] || [],
      author: map["author"],
      author_kind: map["author_kind"],
      omitted: map["omitted"],
      priority: map["priority"],
      cycle: map["cycle"],
      due: map["due"] && Date.from_iso8601!(map["due"]),
      updated_at: parse_time(map["updated_at"]),
      finding: load_finding(map)
    }
  end

  defp load_finding(map) do
    %Finding{
      state: known(map["state"], Finding.states()),
      rule: map["rule"],
      quote: map["quote"],
      source_url: map["source_url"],
      since: parse_time(map["since"]),
      waiting_for: map["waiting_for"] && known(map["waiting_for"], Finding.waits()),
      missing_releases: map["missing_releases"]
    }
  end

  defp known(text, atoms),
    do: Enum.find(atoms, &(Atom.to_string(&1) == text)) || raise("unknown value #{text}")

  defp parse_time(nil), do: nil

  defp parse_time(text) do
    {:ok, time, 0} = DateTime.from_iso8601(text)
    time
  end
end
