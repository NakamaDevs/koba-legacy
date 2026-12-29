defmodule Koba.Work.Heavy do
  @moduledoc """
  The places for the heavy steps: the checks, the push, the tests on the main branch, and the release. A step
  without a place waits in order, and the database keeps the order. See
  `docs/specs/k46-stay-up-on-a-busy-computer.md`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Repo, Work}
  alias Koba.Tasks.Lanes
  alias Koba.Work.{Attempt, Run}

  @steps [9, 12, 14, 16]
  # A correction by Claude (`fix`) has no place, because the program of its step comes again and asks for one.
  @kinds ~w(program claude)
  # On macOS the load can be high while much of the processor is free, so both must be high.
  @busy 80
  # One number for all processes that ask PostgreSQL for a place.
  @lock 1_050_046

  def steps, do: @steps
  def heavy?(step, kind), do: step in @steps and kind in @kinds

  @doc """
  The load of the last minute on this computer, and the work of its processor in percent. Each one is nil when
  the computer does not say it. The configuration of the tests gives its own.
  """
  def measure do
    case Application.get_env(:koba, :work_measure) do
      nil -> %{load: load(), processor: Lanes.processor()}
      measure -> measure
    end
  end

  @doc "Only the load, for a page."
  def load, do: read(:os.type())

  defp read({:unix, :darwin}) do
    case Koba.Program.cmd("/usr/sbin/sysctl", ["-n", "vm.loadavg"]) do
      {text, 0} -> text |> String.trim_leading("{ ") |> number()
      _ -> nil
    end
  end

  defp read(_system) do
    case File.read("/proc/loadavg") do
      {:ok, text} -> number(text)
      _ -> nil
    end
  end

  defp number(text) do
    # Some languages write a comma.
    case text |> String.replace(",", ".") |> Float.parse() do
      {load, _} -> load
      :error -> nil
    end
  end

  @doc "The limits: how many heavy steps work at the same time on one computer, and the highest load."
  def limits do
    setting = Work.setting()
    {setting.heavy_steps, setting.load_limit || default_load()}
  end

  @doc "The highest load without a setting."
  def default_load do
    # Erlang can have fewer schedulers than the computer has cores.
    case :erlang.system_info(:logical_processors) do
      cores when is_integer(cores) -> 6 * cores
      :unknown -> 6 * System.schedulers_online()
    end
  end

  @doc "The runs with a heavy step that works now, with this step."
  def working do
    Repo.all(
      from(r in Run,
        join: a in Attempt,
        on: a.run_id == r.id,
        where: is_nil(r.finished_at) and a.state in ["starting", "working"],
        where: a.step in @steps and a.kind in @kinds,
        order_by: a.started_at,
        select: {r, a.step}
      )
    )
  end

  @doc "The runs that wait for a place, in their order."
  def waiting do
    Repo.all(
      from(r in Run,
        # The queue of tickets holds the others.
        where: is_nil(r.finished_at) and not is_nil(r.queued_at) and is_nil(r.held),
        order_by: [r.queued_at, r.id]
      )
    )
  end

  @doc """
  Why this step cannot start now, or nil. Only for a transaction that also starts the step: two processes that
  ask at the same time get their answers one after the other.
  """
  def refusal(run, measure) do
    Repo.query!("select pg_advisory_xact_lock($1)", [@lock])
    reason(run, measure, working(), waiting(), limits())
  end

  @doc "The same from its parts. Each computer has its own places, and Koba knows only the load of this one."
  def reason(run, measure, working, waiting, {places, highest}) do
    here = for {other, step} <- working, other.server == run.server, do: {other, step}

    before =
      waiting
      |> Enum.filter(&(&1.server == run.server))
      |> Enum.take_while(&(&1.id != run.id))

    cond do
      length(here) >= places -> {:places, here}
      before != [] -> {:turn, length(before)}
      run.server == nil and busy?(measure, highest) -> {:load, highest}
      true -> nil
    end
  end

  # Without a number, only the places count.
  def busy?(%{load: load, processor: processor}, highest),
    do: load != nil and load >= highest and (processor || 0) >= @busy

  @doc "What the page says about a step that waits."
  def text(step, {:places, working}) do
    {names, are} =
      case Enum.map(working, fn {run, _step} -> name(run) end) do
        [one] -> {one, "is"}
        many -> {Enum.join(Enum.drop(many, -1), ", ") <> " and " <> List.last(many), "are"}
      end

    "Step #{step} is in the queue. Koba does only a few heavy steps at the same time, for example tests. " <>
      "#{names} #{are} first."
  end

  def text(step, {:turn, 1}), do: "Step #{step} is in the queue. 1 ticket is before it."
  def text(step, {:turn, n}), do: "Step #{step} is in the queue. #{n} tickets are before it."

  def text(step, {:load, highest}),
    do: "Step #{step} waits until this computer is less busy. Its load is above #{highest}."

  @doc "The ticket of a run."
  def name(run),
    do: "#{run.repository} #{if run.number =~ "-", do: run.number, else: "#" <> run.number}"

  @doc "Gives the IDs of the runs that can start now, and tells the others for what they wait."
  def ready do
    case waiting() do
      [] ->
        []

      waiting ->
        limits = limits()
        {measure, working} = {measure(), working()}

        {ready, _} =
          Enum.reduce(waiting, {[], working}, fn run, {ready, working} ->
            others = Enum.reject(waiting, &(&1.id in ready))

            case reason(run, measure, working, others, limits) do
              nil ->
                {[run.id | ready], [{run, run.step} | working]}

              reason ->
                tell(run, text(run.step, reason))
                {ready, working}
            end
          end)

        Enum.reverse(ready)
    end
  end

  @doc "Says on the page for what a run waits now."
  def tell(%{message: text}, text), do: :ok

  # The owner can stop the run in this time.
  def tell(run, text) do
    mine = from(r in Run, where: r.id == ^run.id and not is_nil(r.queued_at))
    Repo.update_all(mine, set: [message: text])
    Work.broadcast()
  end
end
