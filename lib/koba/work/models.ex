defmodule Koba.Work.Models do
  @moduledoc """
  Which model does a step, and what each model costs. See `docs/specs/k50-model-of-a-step.md`.

  The settings are a map: the number of a step, `fix` for the correction of a program, or `better` for
  the try after a failure, each with the name of a model.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Repo, Work}
  alias Koba.RunsReview.Usage
  alias Koba.Sessions.Session
  alias Koba.Tickets.Progress
  alias Koba.Work.Attempt

  # The aliases of Claude Code, from `claude --help` and code.claude.com/docs/en/model-config. Without the
  # ones that say the same (`default`, `best`), or that are for a mode without steps (`opusplan`).
  @names ~w(haiku sonnet opus fable)
  # Claude can do these. A program of Koba does the others, and Claude only corrects its failure.
  @steps [1, 2, 3, 5, 7, 8, 10, 11, 16, 19, 20]
  @simple ~w(2 16 fix)
  @keys Enum.map(@steps, &to_string/1) ++ ~w(fix)

  def names, do: @names

  @doc "What can have a model of its own, in the order of the page."
  def places do
    for key <- @keys, do: %{key: key, name: title(key), simple?: key in @simple}
  end

  defp title("fix"), do: "Correction of a program"

  defp title(key) do
    {number, name} = List.keyfind(Progress.steps(), String.to_integer(key), 0)
    "#{number}. #{name}"
  end

  @doc "Saves the settings. An empty name means the default of Claude Code."
  def save(%{} = models, short_reviews?) do
    models = Map.reject(models, fn {_, name} -> name == "" end)

    if Enum.all?(models, fn {key, name} -> key in ["better" | @keys] and name in @names end),
      do: Work.save_setting(models: models, short_reviews: short_reviews? == true),
      else: {:error, "Koba does not know this model"}
  end

  ## The model of the next try

  @doc "The model for the next try of a step, or nil for the default of Claude Code."
  def choose(models, attempts, step, kind) do
    if model = models[key(step, kind)] do
      if weak_before?(attempts, step, kind), do: models["better"], else: model
    end
  end

  defp key(_step, "fix"), do: "fix"
  defp key(step, _kind), do: to_string(step)

  # A stop says nothing about the model, so the try before it counts.
  defp weak_before?(attempts, step, kind) do
    attempts = Enum.reject(attempts, &(&1.old or &1.state == "stopped"))

    case Enum.split_while(Enum.reverse(attempts), &(not same?(&1, step, kind))) do
      {later, [last | _]} -> weak?(last, Enum.reverse(later))
      {_, []} -> false
    end
  end

  defp same?(attempt, step, kind), do: attempt.step == step and attempt.kind == kind

  # If the result of a try was not good enough. `later` has the attempts until the next try of this kind.
  defp weak?(%{state: "failed"} = attempt, _later), do: Work.talked?(attempt)
  defp weak?(attempt, later), do: corrected?(attempt, later)

  # The program runs again after a correction, and its status decides.
  defp corrected?(%{kind: "fix"} = attempt, later),
    do: match?(%{state: "failed"}, Enum.find(later, &same?(&1, attempt.step, "program")))

  # A new review after a change of the files is not a defect of the last review.
  defp corrected?(%{step: 10}, _later), do: false

  defp corrected?(%{step: step}, later) do
    Enum.any?(later, fn
      %{state: "returned", proof: %{"missing" => missing}} ->
        Enum.any?(missing, &(&1["step"] == step))

      %{state: "changes_needed"} ->
        step in [7, 11]

      %{state: "handed_over", step: 16} ->
        step == 16

      _ ->
        false
    end)
  end

  @doc "The name of the model of a try, or nil. Claude Code says it after the start."
  def name(attempt), do: attempt.model || attempt.asked_model

  ## The report

  @doc """
  One row for each step and model, with all tries that ended: how many runs and tries, how many failed or
  were corrected later, the seconds of work, the cost at API prices, and the text of the use.
  """
  def report do
    attempts = Repo.all(query())
    known = known(attempts)
    account = Usage.account()

    rows =
      for {_run, attempts} <- Enum.group_by(attempts, & &1.run_id),
          {attempt, index} <- Enum.with_index(attempts),
          attempt.kind in ~w(claude fix) and attempt.finished_at != nil do
        later =
          attempts
          |> Enum.drop(index + 1)
          |> Enum.take_while(&(not same?(&1, attempt.step, attempt.kind)))

        key = key(attempt.step, attempt.kind)
        {{key, name(attempt) || known[attempt.id]}, attempt, later}
      end

    rows
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.map(fn {{key, model}, rows} -> row(key, model, rows, account) end)
    |> Enum.sort_by(&{order(&1.key), &1.model || "~"})
  end

  # The full proof can have a long output, and only the missing condition is necessary.
  defp query do
    from(a in Attempt,
      order_by: [a.run_id, a.position],
      select: %{
        id: a.id,
        run_id: a.run_id,
        step: a.step,
        kind: a.kind,
        state: a.state,
        asked_model: a.asked_model,
        model: a.model,
        cost: a.cost,
        payment: a.payment,
        tokens_in: a.tokens_in,
        tokens_out: a.tokens_out,
        worked: a.worked,
        finished_at: a.finished_at,
        proof: type(fragment("jsonb_build_object('missing', ?->'missing')", a.proof), :map)
      }
    )
  end

  # The ID of a try is the ID of its session.
  defp known(attempts) do
    ids =
      for a <- attempts, a.kind in ~w(claude fix), name(a) == nil, do: a.id

    from(s in Session,
      where: s.session in ^ids and not is_nil(s.model),
      select: {s.session, s.model}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp row(key, model, rows, account) do
    attempts = Enum.map(rows, &elem(&1, 1))
    parts = Usage.parts(attempts)

    %{
      key: key,
      name: title(key),
      model: model,
      runs: attempts |> Enum.uniq_by(& &1.run_id) |> length(),
      tries: length(attempts),
      failed: Enum.count(attempts, &(&1.state == "failed")),
      corrected:
        Enum.count(rows, fn {_, attempt, later} ->
          attempt.state not in ~w(failed stopped) and corrected?(attempt, later)
        end),
      seconds: attempts |> Enum.map(& &1.worked) |> Enum.sum(),
      # Only the dollars that an API key pays. One function decides this number and the text: a subscription
      # shows tokens, and never money (#168).
      cost: Usage.dollars(parts, account),
      use: Usage.cost_text(parts, account),
      use_of_a_try: parts |> Usage.each(length(attempts)) |> Usage.cost_text(account)
    }
  end

  defp order("fix"), do: 21
  defp order(key), do: String.to_integer(key)
end
