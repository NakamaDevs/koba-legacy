defmodule KobaWeb.MadoSocket do
  @moduledoc """
  One connection of the interface Mado. It sends A2UI v1.0 messages as JSON texts, and it gets the `action`
  messages of the client. `KobaWeb.Mado` checked the access before. `Koba.Mado.Session` has the state and
  does each press. See `docs/mado.md`.

  The regions change when Koba changes: this process subscribes to the topics of the pages Home, Day,
  "Queue & runs", Plan, Releases, and Notifications. A timer reads again every 5 seconds, for what has no
  topic.
  """
  @behaviour WebSock

  alias Koba.Mado.{Conversations, Session}
  alias Koba.{ServerMode, SignIn}

  @tick 5_000
  # Milliseconds that the process waits for more changes before it reads again.
  @soon 150
  @longest 64_000

  @impl true
  def init(%{sign_in: sign_in}) do
    Koba.Work.subscribe()
    Koba.Notices.subscribe()
    Koba.Planner.subscribe()
    Koba.Observer.subscribe()
    Koba.ReleaseHistory.subscribe()
    Conversations.subscribe()
    Process.send_after(self(), :tick, @tick)
    push(%{session: Session.open(), sign_in: sign_in, soon: false, job: nil})
  end

  @impl true
  def handle_in({text, [opcode: :text]}, state) when byte_size(text) <= @longest do
    actions =
      case Jason.decode(text) do
        {:ok, %{"messages" => messages}} when is_list(messages) -> messages
        {:ok, messages} when is_list(messages) -> messages
        _ -> []
      end

    actions
    |> Enum.reduce(state, fn
      %{"action" => %{"name" => "" <> name, "surfaceId" => surface} = action}, state ->
        context = if is_map(action["context"]), do: action["context"], else: %{}
        if surface in Session.surfaces(), do: act(state, name, context), else: state

      _other, state ->
        state
    end)
    |> push()
  end

  def handle_in(_message, state), do: {:ok, state}

  defp act(state, name, context) do
    {session, job} = Session.act(state.session, name, context)
    state = %{state | session: session}
    if job, do: work(state, job), else: state
  end

  # Another process does the job, so this one still answers the client.
  defp work(state, job) do
    socket = self()
    ref = make_ref()

    {:ok, _pid} =
      Task.Supervisor.start_child(Koba.Work.Programs, fn ->
        send(socket, {:mado_done, ref, job.()})
      end)

    %{state | job: ref}
  end

  @impl true
  def handle_info({:mado_done, ref, result}, %{job: ref} = state),
    do: push(%{state | job: nil, session: Session.done(state.session, result)})

  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, @tick)

    if signed_in?(state) do
      {:push, frames, state} = push(state)
      {:push, [{:ping, ""} | frames], state}
    else
      {:stop, :normal, state}
    end
  end

  def handle_info(:read, state), do: push(%{state | soon: false})

  def handle_info(message, %{soon: soon} = state) do
    if not soon, do: Process.send_after(self(), :read, @soon)
    {:ok, %{state | soon: true, session: Session.info(state.session, message)}}
  end

  @impl true
  def terminate(_reason, _state), do: :ok

  # On a server, the connection ends with the session of the owner.
  defp signed_in?(%{sign_in: nil}), do: not ServerMode.on?()

  defp signed_in?(%{sign_in: hash}) do
    settings = ServerMode.settings()
    settings != nil and SignIn.find_hash(settings, hash, DateTime.utc_now()) != nil
  end

  defp push(state) do
    {messages, session} = Session.flush(state.session)
    {:push, Enum.map(messages, &{:text, Jason.encode!([&1])}), %{state | session: session}}
  end
end
