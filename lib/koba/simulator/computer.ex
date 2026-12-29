defmodule Koba.Simulator.Computer do
  @moduledoc """
  The invented second computer of a local pilot. It is a computer of the page Computers with the name
  `pilot-computer`, and it is always connected.

  It has no network connection. It gets each message of the server as a connector does, checks it with
  `Koba.Computers.Message`, and gives it to the real `Koba.Connector.Work`, which works in the clones of the
  pilot. Each answer goes through the same checks as a message of a real connector. So a pilot can start,
  follow, and stop a step on "another computer", and it can see a refusal: the file of this computer forbids
  a deploy. See `docs/local.md` and `Koba.Computers.Steps`.
  """
  use GenServer

  require Logger

  alias Koba.{Computers, Outside, Repo}
  alias Koba.Computers.{Computer, Connections, Message, Steps}
  alias Koba.Connector.{Settings, State, Work}

  @name "pilot-computer"

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    # The database, the connections, and the pages start after this process.
    Process.send_after(self(), :begin, 3_000)
    {:ok, %{id: nil, work: nil, tries: 0}}
  end

  @impl true
  def handle_info(:begin, %{id: nil} = state) do
    case begin() do
      {:ok, id, work} ->
        send(self(), :state)
        {:noreply, %{state | id: id, work: work}}

      {:error, reason} ->
        if state.tries < 20, do: Process.send_after(self(), :begin, 3_000)

        if state.tries == 19,
          do: Logger.warning("The invented computer of the pilot did not start: #{reason}")

        {:noreply, %{state | tries: state.tries + 1}}
    end
  end

  # The state of the clones, now and every minute.
  def handle_info(:state, state) do
    Process.send_after(self(), :state, 60_000)

    with {:ok, settings} <- Settings.read(home()) do
      fields =
        settings |> State.all("rex") |> Jason.encode!() |> Jason.decode!() |> Map.put("id", nil)

      with {:ok, {:state, _id, read}} <- Message.from_computer("state", fields),
           do: Computers.save_state(state.id, read, DateTime.utc_now())
    end

    {:noreply, state}
  end

  # A request of the server, as `KobaWeb.ComputerChannel` would push it.
  def handle_info({:ask, name, fields}, state) do
    fields = fields |> Jason.encode!() |> Jason.decode!()

    case Message.from_server(name, fields) do
      {:ok, {:start_step, id, step}} -> Work.start(state.work, id, step)
      {:ok, {:follow_step, id}} -> Work.follow(state.work, id)
      {:ok, {:stop_step, id}} -> Work.stop(state.work, id)
      {:ok, {:step_text, id, text}} -> Work.text(state.work, id, text)
      {:ok, {:result_saved, result}} -> Work.saved(state.work, result)
      {:ok, {:read, _id}} -> send(self(), :state)
      {:ok, {:read_folder, _id, _folder}} -> send(self(), :state)
      {:ok, :replaced} -> :ok
      {:error, id, reason} -> Steps.refused(state.id, id, reason)
    end

    {:noreply, state}
  end

  # An answer of the work, as a connector would send it.
  def handle_info({:work, name, fields}, state) do
    fields = fields |> Jason.encode!() |> Jason.decode!()

    case Message.from_computer(name, fields) do
      {:ok, {:step, id, progress}} ->
        Steps.progress(state.id, id, progress)

      {:ok, {:result, id, result}} ->
        if Steps.result(state.id, id, result) == :ok, do: Work.saved(state.work, result.result)

      {:ok, {:refused, id, reason}} ->
        Steps.refused(state.id, id, reason)
        Computers.broadcast({:computer_refused, state.id, reason})

      _ ->
        Logger.warning("The invented computer made a message that the server refuses: #{name}")
    end

    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp begin do
    true = Outside.simulated?()
    home = home()
    file = Path.join(home, ".koba/connector.json")

    unless File.exists?(file) do
      File.mkdir_p!(Path.dirname(file))

      File.write!(
        file,
        Jason.encode!(
          %{
            server:
              "http://127.0.0.1:#{Application.get_env(:koba, KobaWeb.Endpoint)[:http][:port]}",
            folders: [%{name: "workspace", path: Application.fetch_env!(:koba, :workspace)}],
            # So a pilot can see a refusal of the computer.
            forbid: ["deploy"]
          },
          pretty: true
        )
      )
    end

    id = computer()
    :ok = Connections.enter(id)
    {:ok, work} = Work.start_link(home, self())
    {:ok, id, work}
  rescue
    error -> {:error, Exception.message(error)}
  catch
    :exit, _ -> {:error, "a process of Koba is not ready"}
  end

  # The key of this computer is random, and nobody has it, so no connector can connect as this computer.
  defp computer do
    import Ecto.Query, only: [from: 2]

    case Repo.one(from c in Computer, where: c.name == ^@name, select: c.id) do
      nil ->
        key = Computers.hash(Base.encode64(:crypto.strong_rand_bytes(32)))
        Repo.insert!(%Computer{name: @name, key_hash: key}).id

      id ->
        id
    end
  end

  defp home, do: Koba.Work.home()
end
