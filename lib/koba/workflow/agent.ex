defmodule Koba.Workflow.Agent do
  @moduledoc "A local Jido agent with an append-only thread of decisions."
  use Jido.Agent, name: "koba_workflow"

  alias Jido.{Persistence, Thread}

  @namespace "koba/workflows"
  @limit 512_000

  state do
    schema(Jido.Joi.object(%{thread: Jido.Joi.map()}))
  end

  routes do
    signal_source("/koba/workflows")

    route "workflow.record", as: :record do
      action %{event: event},
        schema: Jido.Joi.object(%{event: Jido.Joi.map()}),
        context: context do
        {:ok, thread} = Thread.decode(context.agent_state.thread)
        entry = %{kind: event["kind"], payload: event}
        updated = thread |> Thread.append(entry) |> Thread.encode()
        {:ok, %{context.agent_state | thread: updated}}
      end
    end
  end

  def load(id, namespace \\ @namespace) do
    with {:ok, agent, revision} <-
           Persistence.load_agent_with_revision(Koba.Jido, __MODULE__, id, namespace: namespace),
         {:ok, thread} <- Thread.decode(agent.state.thread) do
      {:ok,
       %{agent: agent, revision: revision, events: Enum.map(Thread.to_list(thread), & &1.payload)}}
    end
  end

  def empty(id) do
    thread = Thread.new(id: id) |> Thread.encode()
    agent = instantiate!(id: id, state: %{thread: thread})
    %{agent: agent, revision: 0, events: []}
  end

  def save(record, event, namespace \\ @namespace) do
    signal = record_signal!(%{event: event})

    with {:ok, agent, []} <- cmd(record.agent, signal),
         :ok <- fits(agent),
         :ok <-
           Persistence.save_agent(Koba.Jido, agent,
             namespace: namespace,
             expected_revision: record.revision,
             revision: record.revision + 1
           ) do
      {:ok, record.events ++ [event]}
    end
  end

  defp fits(agent) do
    if byte_size(Jason.encode!(agent.state.thread)) <= @limit,
      do: :ok,
      else: {:error, :history_limit}
  end
end
