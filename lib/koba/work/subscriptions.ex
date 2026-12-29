defmodule Koba.Work.Subscriptions do
  @moduledoc """
  The subscriptions of the owner that the agents use: what each one said about its limit, the tokens and the
  steps that used it, and if a paid API key is in the way. Koba reads the words of the programs. It never
  reads, copies or shows a sign-in secret, and a number that no program gave is "not known".
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Command, Repo, ServerMode, Work}
  alias Koba.Work.{Attempt, Attempts, Events, Profiles, Reservation, Run, Subscription, Workload}

  # The names of the variables with a paid key. Koba looks only if they have a value.
  @paid ~w(ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN OPENAI_API_KEY CODEX_API_KEY)
  @days 7
  # Milliseconds that the answer of `codex login status` stays in memory.
  @age 60_000

  def paid_names, do: @paid

  @doc "The names of the paid keys in the environment of Koba. Never their values."
  def paid_keys,
    do: Enum.filter(@paid, &(System.get_env(&1) not in [nil, ""]))

  @doc "The ID of a subscription."
  def key(adapter, account, node),
    do: "#{adapter || "claude-code"}:#{account || "default"}:#{node}"

  @doc "The subscription that an attempt uses: its adapter, account and node."
  def of(run, attempt) do
    reservation = Repo.get(Reservation, attempt.id)
    profile = reservation && Profiles.settings().profiles[reservation.profile_id]
    node = if run.server, do: "rex:" <> run.server, else: "local"

    %{
      adapter: attempt.adapter || (profile && profile["adapter"]) || "claude-code",
      account: (profile && profile["account"]) || "default",
      node: node,
      profile_id: reservation && reservation.profile_id
    }
  end

  @doc """
  Reads the new lines of an attempt for the tokens and the limit of its subscription, and keeps them. When the
  subscription refused the turn and another permitted profile can do the step, the attempt ends as
  "switched", and the next attempt starts with a handoff. It gives the attempt as it is now.
  """
  def seen(run, attempt, text) do
    attempt =
      case Events.last(text, "result") do
        %{} = result -> attempt |> tokens(result) |> limit(run, result)
        _ -> attempt
      end

    if attempt.finished_at, do: Workload.ended(run, attempt)
    switch(run, attempt)
  rescue
    # The step is more important than its numbers.
    _ -> attempt
  end

  defp tokens(attempt, %{"tokens" => %{"input" => input, "output" => output}})
       when is_integer(input) and is_integer(output) do
    if {attempt.tokens_in, attempt.tokens_out} == {input, output},
      do: attempt,
      else: Attempts.update(attempt, tokens_in: input, tokens_out: output)
  end

  defp tokens(attempt, _result), do: attempt

  defp limit(attempt, run, result) do
    info = result["limit"]
    refused? = result["error"] == "rate_limit"

    # An old line of an earlier turn says nothing new, and each look reads it again.
    fresh? = is_integer(result["at"]) and System.os_time(:second) - result["at"] < 120

    if fresh? and (is_map(info) or refused?) do
      info = if is_map(info), do: info, else: %{}
      %{adapter: adapter, account: account, node: node} = of(run, attempt)

      resets =
        case {info["resetsAt"], result["resets"]} do
          {at, _} when is_integer(at) -> DateTime.from_unix!(at)
          {_, at} when is_integer(at) -> DateTime.from_unix!(at)
          _ -> attempt.resume_at
        end

      Repo.insert!(
        %Subscription{
          id: key(adapter, account, node),
          adapter: adapter,
          account: account,
          node: node,
          status: if(refused?, do: "rejected", else: info["status"]),
          limit_type: info["rateLimitType"],
          utilization: if(is_number(info["utilization"]), do: info["utilization"] / 1),
          resets_at: resets && DateTime.truncate(resets, :second),
          seen_at: DateTime.utc_now(:second)
        },
        on_conflict: {:replace_all_except, [:id]},
        conflict_target: :id
      )
    end

    attempt
  end

  # The same conversation waits for the reset. With another permitted profile, the step goes on there now.
  defp switch(run, %{state: "waits", resume_at: %DateTime{} = reset} = attempt)
       when attempt.kind in ["claude", "fix"] do
    case Profiles.alternative(run, attempt) do
      nil ->
        attempt

      choice ->
        message =
          "The subscription of this step is at its limit until #{Koba.Tasks.clock(reset)}. " <>
            "Koba gives step #{attempt.step} to the profile #{choice.id}, with a handoff. " <>
            "The old conversation stays as it is."

        Attempts.update(attempt,
          state: "switched",
          resume_at: nil,
          message: message,
          finished_at: DateTime.utc_now(:second)
        )
    end
  end

  defp switch(_run, attempt), do: attempt

  @doc "Until when this subscription refuses work, or nil."
  def limited(adapter, account, node, now \\ DateTime.utc_now()) do
    case rows()[key(adapter, account, node)] do
      %{status: "rejected", resets_at: %DateTime{} = at} ->
        if DateTime.compare(at, now) == :gt, do: at

      _ ->
        nil
    end
  end

  defp rows do
    if ServerMode.on?(), do: %{}, else: Map.new(Repo.all(Subscription), &{&1.id, &1})
  rescue
    # The table is not there before the migration.
    _ -> %{}
  end

  @doc """
  What `codex login status` says on this computer: `:cli` for a sign-in with a subscription, `:paid` for an
  API key, `:missing_access` without a sign-in, or `:unknown`. The command reads no secret and calls no model.
  """
  def codex_status do
    now = System.monotonic_time(:millisecond)

    case :persistent_term.get({__MODULE__, :codex}, nil) do
      {time, status} when now - time < @age ->
        status

      _ ->
        status = read_codex()
        :persistent_term.put({__MODULE__, :codex}, {now, status})
        status
    end
  end

  defp read_codex do
    case Command.run(["codex", "login", "status"], timeout: 10) do
      {text, 0} ->
        cond do
          text =~ ~r/api key/i -> :paid
          text =~ ~r/logged in/i -> :cli
          true -> :unknown
        end

      {text, _} ->
        if text =~ ~r/not logged in/i, do: :missing_access, else: :unknown
    end
  rescue
    _ -> :unknown
  catch
    _, _ -> :unknown
  end

  @doc """
  One row for each subscription that Koba knows or used in the last days: what it said about its limit, and
  the steps, the tokens and the cost at the prices of the API. `nil` is "not known", and never zero.
  """
  def view(now \\ DateTime.utc_now()) do
    saved = rows()
    used = usage(now)

    known =
      for profile <- Profiles.list(),
          do: key(profile["adapter"], profile["account"], profile["node"])

    ids =
      Enum.uniq(
        Map.keys(saved) ++ Map.keys(used) ++ known ++ [key("claude-code", "default", "local")]
      )

    for id <- Enum.sort(ids) do
      [adapter, account, node] = String.split(id, ":", parts: 3)
      row = saved[id]
      use = used[id] || %{steps: 0, tokens_in: nil, tokens_out: nil, cost: 0.0, by_step: []}

      limited? =
        row != nil and row.status == "rejected" and row.resets_at != nil and
          DateTime.compare(row.resets_at, now) == :gt

      percent = row && row.utilization && round(row.utilization * 100)

      %{
        id: id,
        adapter: adapter,
        account: account,
        node: node,
        status: row && row.status,
        limited: limited?,
        limit_type: row && row.limit_type,
        used_percent: percent,
        left_percent: percent && max(0, 100 - percent),
        resets_at: row && row.resets_at,
        seen_at: row && row.seen_at,
        steps: use.steps,
        tokens_in: use.tokens_in,
        tokens_out: use.tokens_out,
        cost: use.cost,
        by_step: use.by_step
      }
    end
  end

  # The attempts of the last days by subscription. An attempt without a profile used the default account.
  defp usage(now) do
    since = now |> DateTime.add(-@days, :day) |> DateTime.truncate(:second)
    profiles = Profiles.settings().profiles

    rows =
      Repo.all(
        from(a in Attempt,
          join: r in Run,
          on: r.id == a.run_id,
          left_join: b in Reservation,
          on: b.attempt_id == a.id,
          where: a.kind in ["claude", "fix"] and a.started_at >= ^since,
          select: %{
            step: a.step,
            adapter: a.adapter,
            profile: b.profile_id,
            server: r.server,
            tokens_in: a.tokens_in,
            tokens_out: a.tokens_out,
            cost: a.cost
          }
        )
      )

    rows
    |> Enum.group_by(fn row ->
      profile = row.profile && profiles[row.profile]
      node = if row.server, do: "rex:" <> row.server, else: "local"
      key(row.adapter || (profile && profile["adapter"]), profile && profile["account"], node)
    end)
    |> Map.new(fn {id, rows} ->
      {id,
       %{
         steps: length(rows),
         tokens_in: total(rows, :tokens_in),
         tokens_out: total(rows, :tokens_out),
         cost: rows |> Enum.map(&(&1.cost || 0.0)) |> Enum.sum(),
         by_step:
           rows
           |> Enum.frequencies_by(& &1.step)
           |> Enum.sort()
           |> Enum.map(fn {step, count} -> %{step: step, attempts: count} end)
       }}
    end)
  rescue
    _ -> %{}
  end

  # No attempt gave a number, so the total is not known.
  defp total(rows, field) do
    case rows |> Enum.map(&Map.get(&1, field)) |> Enum.reject(&is_nil/1) do
      [] -> nil
      values -> Enum.sum(values)
    end
  end

  @doc "The kind of step for the choices of the owner: \"review\" for step 10, or the kind of the attempt."
  def use(10, "claude"), do: "review"
  def use(_step, kind), do: kind

  def uses, do: ~w(claude fix review)

  @doc """
  Saves the first and the second choice for one kind of step. `second` is the ID of a profile, "wait", or
  empty for the order of the policy.
  """
  def choose(use, first, second) do
    ids = Enum.map(Profiles.list(), & &1["id"])
    first = blank(first)
    second = blank(second)

    cond do
      use not in uses() ->
        {:error, "Select work, a correction or a review."}

      first != nil and first not in ids ->
        {:error, "Koba does not know the first profile."}

      second not in [nil, "wait" | ids] ->
        {:error, "Select a profile or \"wait\" as the second choice."}

      first != nil and first == second ->
        {:error, "The second choice must be another profile."}

      true ->
        choices = Work.setting().choices || %{}

        choice =
          %{"first" => first, "second" => second}
          |> Enum.reject(fn {_, value} -> is_nil(value) end)
          |> Map.new()

        choices =
          if choice == %{}, do: Map.delete(choices, use), else: Map.put(choices, use, choice)

        Work.save_setting(choices: choices)
    end
  end

  defp blank(value) when value in [nil, ""], do: nil
  defp blank(value), do: value
end
