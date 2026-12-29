defmodule Koba.Keeper do
  @moduledoc """
  Holds one part of Koba and starts it again when it ends, without a limit but with more time between two
  starts. So a part that always fails never ends the pages. See `docs/specs/k46-stay-up-on-a-busy-computer.md`.
  """
  use GenServer

  require Logger

  # Milliseconds. After a part worked for the longest wait, the next wait is the first one again.
  @waits {1_000, 60_000}

  @doc "The specification of the part, with the same identifier. `{child, first, longest}` has its own waits."
  def child_spec({_child, _first, _longest} = options) do
    spec = options |> elem(0) |> Supervisor.child_spec([])

    %{
      id: spec.id,
      start: {__MODULE__, :start_link, [put_elem(options, 0, spec)]},
      # The part itself has a limit for its end.
      shutdown: :infinity,
      type: :supervisor
    }
  end

  def child_spec(child), do: child_spec({child, elem(@waits, 0), elem(@waits, 1)})

  def start_link(options), do: GenServer.start_link(__MODULE__, options)

  @impl true
  def init({spec, first, longest}) do
    Process.flag(:trap_exit, true)
    state = %{spec: spec, first: first, longest: longest, wait: first, pid: nil, since: nil}
    {:ok, start(state)}
  end

  @impl true
  def handle_info(:start, state), do: {:noreply, start(state)}

  def handle_info({:EXIT, pid, reason}, %{pid: pid} = state) when pid != nil do
    state = if now() - state.since >= state.longest, do: %{state | wait: state.first}, else: state
    {:noreply, later(%{state | pid: nil}, reason)}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{pid: nil}), do: :ok

  def terminate(_reason, %{pid: pid, spec: spec}) do
    ref = Process.monitor(pid)
    Process.exit(pid, :shutdown)
    kind = spec[:type] || :worker
    limit = spec[:shutdown] || if(kind == :supervisor, do: :infinity, else: 5_000)
    limit = if limit == :brutal_kill, do: 0, else: limit

    receive do
      {:DOWN, ^ref, :process, _, _} -> :ok
    after
      limit ->
        Process.exit(pid, :kill)
        receive do: ({:DOWN, ^ref, :process, _, _} -> :ok)
    end
  end

  defp start(%{spec: %{start: {module, function, arguments}}} = state) do
    case apply(module, function, arguments) do
      {:ok, pid} -> %{state | pid: pid, since: now()}
      :ignore -> state
      {:error, reason} -> later(state, reason)
    end
  end

  # The reason can have data, so the log gets only its kind.
  defp later(state, reason) do
    name = inspect(state.spec.id)
    Logger.error("#{name} ended (#{kind(reason)}). It starts again in #{state.wait} ms.")
    Process.send_after(self(), :start, state.wait)
    %{state | wait: min(state.wait * 2, state.longest)}
  end

  defp kind({reason, stack}) when is_list(stack), do: kind(reason)
  defp kind({:shutdown, {:failed_to_start_child, _, reason}}), do: kind(reason)
  defp kind(%{__struct__: name}), do: inspect(name)
  defp kind(reason) when is_atom(reason), do: inspect(reason)
  defp kind(_reason), do: "an error"
  defp now, do: System.monotonic_time(:millisecond)
end
