defmodule Koba.Sandbox do
  @moduledoc "Matched experiments and retention decisions. See K72."

  alias Koba.Sandbox.{Provider, Synthetic}

  @limits [:cpu, :memory_bytes, :storage_bytes, :timeout_ms, :rounds, :seed]
  @identity [:ticket, :revision, :fixture, :image, :plan, :host, :architecture, :network, :cache]
  @fields @limits ++ @identity

  def fixture do
    %{
      ticket: "GH-1",
      revision: String.duplicate("a", 40),
      fixture: "sum-v1",
      image: "sha256:" <> String.duplicate("b", 64),
      seed: 1000,
      plan: "sum-check-v1",
      host: "synthetic-local",
      architecture: "beam",
      cpu: 1,
      memory_bytes: 8_388_608,
      storage_bytes: 1_048_576,
      network: "none",
      cache: "cold then warm",
      timeout_ms: 1_000,
      rounds: 2
    }
  end

  def plan(mode, spec, candidates)
      when mode in [:solutions, :engines] and is_map(spec) and is_list(candidates) do
    with true <- valid?(spec),
         true <- length(candidates) in 2..8 and Enum.all?(candidates, &candidate?/1),
         true <-
           hd(candidates).id == "control" and Enum.uniq_by(candidates, & &1.id) == candidates,
         true <- matched?(mode, candidates) do
      key = digest({mode, spec, candidates})

      trials =
        for round <- 1..spec.rounds,
            candidate <- if(rem(round, 2) == 1, do: candidates, else: Enum.reverse(candidates)) do
          id = "#{key}-#{round}-#{candidate.id}"

          %{
            id: id,
            candidate: candidate,
            round: round,
            conditions: spec,
            disk: "disk-" <> id,
            database: "db-" <> id,
            session: "session-" <> id,
            identity: "worker-" <> id,
            port:
              30_000 + (round - 1) * length(candidates) +
                Enum.find_index(candidates, &(&1.id == candidate.id))
          }
        end

      {:ok, %{mode: mode, key: key, trials: trials, candidates: candidates, conditions: spec}}
    else
      _ -> {:error, "Use one complete fixture, a control and matched candidates."}
    end
  end

  def plan(_, _, _), do: {:error, "Choose a solution or engine comparison."}

  defp valid?(spec) do
    Enum.sort(Map.keys(spec)) == Enum.sort(@fields) and
      Enum.all?(@limits, &(is_integer(spec[&1]) and spec[&1] > 0)) and
      Enum.all?(@identity, &(is_binary(spec[&1]) and byte_size(spec[&1]) in 1..128)) and
      spec.rounds in 2..10 and spec.seed <= 100_000 and spec.timeout_ms <= 3_600_000 and
      spec.image =~ ~r/\Asha256:[0-9a-f]{64}\z/ and spec.revision =~ ~r/\A[0-9a-f]{40,64}\z/
  end

  defp candidate?(%{id: id, engine: engine, patch: patch} = candidate) do
    map_size(candidate) == 3 and
      Enum.all?([id, engine, patch], &(is_binary(&1) and &1 =~ ~r/\A[a-z][a-z0-9-]{0,31}\z/))
  end

  defp candidate?(_), do: false
  defp matched?(:solutions, candidates), do: length(Enum.uniq_by(candidates, & &1.engine)) == 1
  defp matched?(:engines, candidates), do: length(Enum.uniq_by(candidates, & &1.patch)) == 1

  defp digest(value) do
    :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
    |> Base.encode16(case: :lower)
  end

  @doc "A restart can reuse only results from this plan. No provider runs twice for an existing ID."
  def run(plan, provider, previous \\ []) do
    saved = Map.new(previous, &{&1.id, &1})

    if map_size(saved) == length(previous) and Enum.all?(previous, &matches?(plan, &1)) do
      rows =
        for trial <- plan.trials do
          Map.get_lazy(saved, trial.id, fn -> execute(trial, provider) end)
        end

      report(plan, rows)
    else
      {:error, "A saved result has a different identity or fixture."}
    end
  end

  defp execute(trial, provider) do
    result =
      Task.async_stream([trial], &measure(&1, provider),
        max_concurrency: 1,
        timeout: trial.conditions.timeout_ms,
        on_timeout: :kill_task
      )
      |> Enum.at(0)

    row =
      case result do
        {:ok, row} -> row
        {:exit, :timeout} -> failed(trial, :limit)
        {:exit, _} -> failed(trial, :failed)
      end

    Map.merge(row, %{id: trial.id, candidate: trial.candidate, round: trial.round})
  end

  defp measure(trial, provider) do
    provider.run(trial)
  rescue
    _ -> failed(trial, :failed)
  catch
    :exit, _ -> failed(trial, :failed)
  end

  defp failed(trial, state) do
    %{
      status: state,
      conditions: trial.conditions,
      checks: [],
      artifacts: [],
      measurements: Provider.measurements()
    }
  end

  defp matches?(plan, row) do
    Enum.any?(plan.trials, fn trial ->
      row.id == trial.id and row.candidate == trial.candidate and
        row.round == trial.round and row.conditions == trial.conditions
    end)
  end

  @doc "A report is a read-only projection for the Work page and the CLI."
  def report(plan, rows) do
    matched =
      length(rows) == length(plan.trials) and Enum.uniq_by(rows, & &1.id) == rows and
        Enum.all?(rows, &matches?(plan, &1))

    correct =
      Enum.all?(rows, fn row ->
        row.status == :passed and row.checks != [] and Enum.all?(row.checks, & &1.passed)
      end)

    summaries =
      for candidate <- plan.candidates do
        trials = Enum.filter(rows, &(&1.candidate == candidate))

        measures =
          for key <- Map.keys(Provider.measurements()), into: %{} do
            values =
              for row <- trials, is_number(row.measurements[key]), do: row.measurements[key]

            {key, spread(values)}
          end

        %{
          candidate: candidate,
          passed: Enum.count(trials, &(&1.status == :passed)),
          trials: length(trials),
          measurements: measures
        }
      end

    %{
      ticket: plan.conditions.ticket,
      mode: plan.mode,
      comparable: matched and correct,
      reason:
        cond do
          not matched -> :mismatch
          not correct -> :failed_checks
          true -> :matched
        end,
      winner: nil,
      rows: rows,
      summaries: summaries
    }
  end

  defp spread([]), do: nil

  defp spread(values) do
    values = Enum.sort(values)
    count = length(values)
    median = (Enum.at(values, div(count - 1, 2)) + Enum.at(values, div(count, 2))) / 2
    %{count: count, median: median, min: hd(values), max: List.last(values)}
  end

  @doc "A plan alone never removes a file. A receipt must contain both measured sizes."
  def retention(state) do
    reason =
      cond do
        state[:owned] != true -> :unknown_owner
        state[:active] != false -> :active
        state[:unique] != false -> :unpublished
        state[:transferred] != true -> :unconfirmed_transfer
        state[:archived] != true -> :missing_archive
        true -> nil
      end

    action =
      cond do
        reason -> :keep
        state[:deleted] == true -> :collected
        true -> :review
      end

    recovered =
      if action == :collected and is_integer(state[:before_bytes]) and
           is_integer(state[:after_bytes]) and
           state.after_bytes >= 0 and state.before_bytes >= state.after_bytes,
         do: state.before_bytes - state.after_bytes

    %{
      action: action,
      reason: reason,
      retained: if(state[:selected], do: [:patch, :report], else: [:report]),
      recovered_bytes: recovered
    }
  end

  def demo do
    candidates = [
      %{id: "control", patch: "original", engine: "synthetic"},
      %{id: "second", patch: "candidate", engine: "synthetic"}
    ]

    {:ok, plan} = plan(:solutions, fixture(), candidates)
    run(plan, Synthetic)
  end
end
