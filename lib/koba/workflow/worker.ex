defmodule Koba.Workflow.Worker do
  @moduledoc """
  The contract for a worker that Koba code gives to a workflow. A plan cannot name one.
  The worker must treat an operation ID as one effect, also after a lost reply.
  """

  @type result :: :passed | {:failed, String.t()}

  @doc "Do one step. A hold means that no effect occurred before the given time."
  @callback run(step :: map(), operation :: String.t()) :: result() | {:hold, DateTime.t()}

  @doc "Find the result of an operation without a new effect."
  @callback lookup(operation :: String.t()) :: {:ok, result()} | :not_found | :unavailable

  @doc "Give each reply to the caller as it arrives. A stopped worker gives `:lost`."
  def each(jobs, timeout, work, save) do
    {:ok, supervisor} = Task.Supervisor.start_link()

    try do
      supervisor
      |> Task.Supervisor.async_stream_nolink(jobs, &{&1, work.(&1)},
        max_concurrency: max(length(jobs), 1),
        timeout: timeout,
        ordered: false,
        on_timeout: :kill_task,
        zip_input_on_exit: true
      )
      |> Enum.reduce_while(:ok, fn reply, :ok ->
        {job, result} =
          case reply do
            {:ok, pair} -> pair
            {:exit, {job, _}} -> {job, :lost}
          end

        case save.(job, result) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    after
      Supervisor.stop(supervisor)
    end
  end
end
