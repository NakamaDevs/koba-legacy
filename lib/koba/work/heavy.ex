defmodule Koba.Work.Heavy do
  @moduledoc """
  The places for the heavy steps: the checks, the push, the tests on the main branch, and the release. A step
  without a place waits in order, and the database keeps the order. See
  `docs/specs/k46-stay-up-on-a-busy-computer.md`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempt, Capacity, Run, Sampler}

  @steps [9, 12, 14, 16]
  # A correction by Claude (`fix`) has no place, because the program of its step comes again and asks for one.
  @kinds ~w(program claude)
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
      nil -> Sampler.read()
      measure -> Map.put_new(measure, :cores, Capacity.cores())
    end
  end

  @doc "The load for a local sample."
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
  def limits(setting \\ Work.setting()) do
    {setting.heavy_steps, setting.load_limit}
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
  def reason(run, measure, working, waiting, {places, _highest} = limits) do
    here = for {other, step} <- working, other.server == run.server, do: {other, step}

    before =
      waiting
      |> Enum.filter(&(&1.server == run.server))
      |> Enum.take_while(&(&1.id != run.id))

    # A remote server has no local observations. Use the owner's limit or one place.
    budget =
      if is_nil(run.server),
        do: Capacity.summary(measure, limits, here, []),
        else: %{target: places || 1, cause: :remote}

    cond do
      budget.target == 0 and budget.cause == :load -> {:load, budget.load_limit}
      budget.target == 0 -> {:capacity, budget.cause}
      length(here) >= budget.target -> full(here, Capacity.limited(budget))
      before != [] -> {:turn, length(before)}
      true -> nil
    end
  end

  defp full(here, nil), do: {:places, here}
  defp full(here, cause), do: {:limited, cause, here}

  @doc "What the page says about a step that waits."
  def text(step, {:places, working}) do
    "Step #{step} is in the queue. Koba does only a few heavy steps at the same time, for example tests. " <>
      first(working)
  end

  def text(step, {:limited, cause, working}) do
    "Step #{step} is in the queue. The limit is one heavy step, because #{Capacity.limit_text(cause)}. " <>
      first(working)
  end

  def text(step, {:turn, 1}), do: "Step #{step} is in the queue. 1 ticket is before it."
  def text(step, {:turn, n}), do: "Step #{step} is in the queue. #{n} tickets are before it."

  def text(step, {:load, highest}),
    do: "Step #{step} waits until this computer is less busy. Its load is above #{highest}."

  def text(step, {:capacity, :memory}), do: "Step #{step} waits for more free memory."

  def text(step, {:capacity, :disk}),
    do: "Step #{step} waits for more disk space in the workspace."

  def text(step, {:capacity, :saturated}), do: "Step #{step} waits until the CPU is less busy."

  def text(step, {:capacity, :recovering}),
    do: "Step #{step} waits for one more CPU reading below 90%."

  defp first(working) do
    {names, are} =
      case Enum.map(working, fn {run, _step} -> name(run) end) do
        [one] -> {one, "is"}
        many -> {Enum.join(Enum.drop(many, -1), ", ") <> " and " <> List.last(many), "are"}
      end

    "#{names} #{are} first."
  end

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
