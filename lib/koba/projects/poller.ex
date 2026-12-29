defmodule Koba.Projects.Poller do
  @moduledoc """
  Reads the files of the repositories after the first read of the workspace, and then every 30 minutes. After
  each read of the files, it reads the sources of the page Security when their last read is older than 6
  hours. A page asks for a read at once with `read_now/0`.
  """
  use GenServer

  require Logger

  alias Koba.Projects.{Scan, Setup}
  alias Koba.Security

  @files :timer.minutes(30)
  @day :timer.minutes(10)
  # Seconds.
  @security 6 * 3600

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Starts a read of the files and of the sources now. Gives false when the process is not there."
  def read_now do
    pid = Process.whereis(__MODULE__)
    if pid, do: send(pid, :read_now)
    pid != nil
  end

  @impl true
  def init(nil) do
    Koba.Workspace.subscribe()
    Setup.recover()
    Process.send_after(self(), :day, @day)
    {:ok, %{reads?: false, security_at: nil}}
  end

  # The message of the day goes out only after the owner confirmed its destination. See `Koba.Day`.
  @impl true
  def handle_info(:day, state) do
    Process.send_after(self(), :day, @day)

    try do
      Koba.Day.send_due()
    rescue
      error ->
        Logger.warning("Koba could not send the message of the day: #{Exception.message(error)}")
    end

    {:noreply, state}
  end

  def handle_info(:workspace_observed, %{reads?: true} = state), do: {:noreply, state}

  def handle_info(:read_now, state), do: {:noreply, read(%{state | security_at: nil})}

  def handle_info(_read, state) do
    Process.send_after(self(), :read, @files)
    {:noreply, read(%{state | reads?: true})}
  end

  defp read(state) do
    Scan.observe()
    now = System.monotonic_time(:second)

    if state.security_at == nil or now - state.security_at >= @security do
      Security.read()
      %{state | security_at: now}
    else
      state
    end
  rescue
    # The next read tries again.
    error ->
      Logger.warning("Koba could not read the files of the projects: #{Exception.message(error)}")
      state
  end
end
