defmodule Koba.LocalJournal do
  @moduledoc """
  Small, local Jido records for a single workspace or run.
  A transition must be pure. A concurrent save can require a new evaluation.
  """

  use Jido.Agent, name: "koba_local_journal"
  alias Jido.Persistence

  state do
    schema(Jido.Joi.object(%{data: Jido.Joi.map()}))
  end

  def read(domain, id) do
    with {:ok, record, _} <- load(domain, id), do: {:ok, record.state.data}
  end

  def update(domain, id, transition) do
    if Koba.ServerMode.on?(), do: {:error, :server_mode}, else: change(domain, id, transition, 4)
  end

  defp change(_domain, _id, _transition, 0), do: {:error, :conflict}

  defp change(domain, id, transition, tries) do
    with {:ok, record, revision} <- current(domain, id),
         {:ok, data} <- transition.(record.state.data) do
      if data == record.state.data do
        {:ok, data}
      else
        with {:ok, changed} <- Jido.Agent.set(record, %{data: data}),
             :ok <- fits(data),
             :ok <-
               Persistence.save_agent(Koba.Jido, changed,
                 namespace: namespace(domain),
                 expected_revision: revision,
                 revision: revision + 1
               ) do
          {:ok, data}
        else
          {:error, :conflict} -> change(domain, id, transition, tries - 1)
          error -> error
        end
      end
    end
  end

  defp current(domain, id) do
    case load(domain, id) do
      {:error, :not_found} -> {:ok, instantiate!(id: id, state: %{data: %{}}), 0}
      result -> result
    end
  end

  defp load(domain, id) do
    Persistence.load_agent_with_revision(Koba.Jido, __MODULE__, id, namespace: namespace(domain))
  end

  defp namespace(domain) when domain in [:outbox, :fixture, :recovery, :pilot],
    do: "koba/local/#{domain}"

  defp fits(data) do
    if byte_size(Jason.encode!(data)) <= 256_000, do: :ok, else: {:error, :journal_limit}
  end
end
