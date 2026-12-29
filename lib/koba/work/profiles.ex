defmodule Koba.Work.Profiles do
  @moduledoc "Local agent settings, admission and budget checks. See K70."
  import Ecto.Query, only: [from: 2]

  alias Koba.{Config, Repo, ServerMode, Work, Workspace}
  alias Koba.Computers.Computer

  alias Koba.Work.{
    AgentSettings,
    Attempt,
    Attempts,
    Models,
    Profile,
    ProfileEvidence,
    Reservation,
    Run
  }

  @lock 1_050_070
  @local_reserve 25
  @blocked "No eligible agent profile. Check Models before you start this step."
  @changed "The agent profile or its budget changed. Check Models before you resume."

  def workspace do
    root = Application.fetch_env!(:koba, :workspace) |> Path.expand()
    :crypto.hash(:sha256, root) |> Base.encode16(case: :lower)
  end

  def settings do
    key = workspace()

    if ServerMode.on?(),
      do: %AgentSettings{workspace: key},
      else: Repo.get(AgentSettings, key) || %AgentSettings{workspace: key}
  end

  def list, do: settings().profiles |> Map.values() |> Enum.sort_by(& &1["id"])

  def nodes do
    servers = for name <- Map.keys(Work.setting().folders), do: {"rex:" <> name, name}
    guests = Repo.all(from c in Computer, order_by: c.name, select: {c.id, c.name})

    [{"local", "This computer"}] ++
      Enum.sort(servers) ++
      Enum.map(guests, fn {id, name} -> {"guest:" <> id, name <> " (guest)"} end)
  end

  def repositories do
    for entry <- Workspace.config()["repositories"], do: entry["repository"]
  end

  @doc "Show local evidence without starting an agent or activating a policy."
  def local_offer(settings, repository) do
    evidence = ProfileEvidence.read("local")
    models = Enum.filter(Models.names(), &match?(%{status: :cli}, evidence[&1]))

    reason =
      cond do
        models != [] ->
          "Recent success with #{Enum.join(models, ", ")}."

        Enum.any?(evidence, fn {_, result} -> result.status == :missing_access end) ->
          "The account or model has no access."

        map_size(evidence) == 0 ->
          "No recent result for the default account in the last 24 hours."

        true ->
          "The last result did not confirm a supported model."
      end

    providers =
      for {id, name} <- Profile.adapters() do
        message = if id == "claude-code", do: reason, else: adapter_reason(id)
        {id, name, message}
      end

    eligible =
      settings.profiles == %{} and settings.policies == %{} and is_binary(repository) and
        repositories() == [repository] and known?(repository) and local_clone?(repository)

    %{providers: providers, models: if(eligible, do: models, else: []), reserve: @local_reserve}
  end

  defp local_clone?(repository) do
    with path when is_binary(path) <- Work.path(repository),
         {:ok, _} <- Path.safe_relative(path),
         {:ok, folder} <- Work.folder(repository),
         {:ok, %{type: :directory}} <- File.lstat(folder) do
      File.exists?(Path.join(folder, ".git"))
    else
      _ -> false
    end
  end

  @doc "Save the first profile and its workspace budget in one transaction."
  def setup_local(repository, model, budget) do
    change(fn settings ->
      offer = local_offer(settings, repository)

      attributes = %{
        "id" => "local-claude",
        "adapter" => "claude-code",
        "account" => "default",
        "node" => "local",
        "models" => [model],
        "actions" => Profile.actions(),
        "reserve" => to_string(@local_reserve),
        "resume" => "same"
      }

      with true <- model in offer.models,
           {:ok, profile} <- Profile.validate(attributes, ["local"]),
           {:ok, policy} <-
             Profile.policy(%{"ids" => [profile["id"]], "budget" => budget}, [profile["id"]]),
           true <- policy["budget"] >= @local_reserve do
        %{settings | profiles: %{profile["id"] => profile}, policies: %{"" => policy}}
      else
        _ -> {:error, "Check the local clone, current model support and ticket budget."}
      end
    end)
  end

  defp adapter_reason(id) when id in ~w(cursor antigravity), do: "Manual editor handoff only."
  defp adapter_reason(_), do: "No verified runner for this adapter."

  def save(attrs), do: put_profile(nil, attrs)
  def update(id, attrs), do: put_profile(id, attrs)

  defp put_profile(id, attrs) do
    change(fn settings ->
      with {:ok, profile} <- Profile.validate(attrs, Enum.map(nodes(), &elem(&1, 0))),
           name = profile["id"],
           true <-
             if(id,
               do: name == id and Map.has_key?(settings.profiles, id),
               else: not Map.has_key?(settings.profiles, name)
             ) do
        %{settings | profiles: Map.put(settings.profiles, name, profile)}
      else
        false -> {:error, "Use a new ID or edit this profile with its original ID."}
        error -> error
      end
    end)
  end

  def policy(scope, attrs) when is_binary(scope) do
    change(fn settings ->
      scope = String.downcase(scope)
      workspace_policy = settings.policies[""]

      allowed =
        if scope == "",
          do: Map.keys(settings.profiles),
          else: workspace_policy && workspace_policy["ids"]

      with true <- scope == "" or known?(scope),
           true <- is_list(allowed),
           {:ok, policy} <- Profile.policy(attrs, allowed),
           true <- scope == "" or policy["budget"] <= workspace_policy["budget"] do
        %{settings | policies: Map.put(settings.policies, scope, policy)}
      else
        false -> {:error, "A repository can only reduce the workspace choices and budget."}
        error -> error
      end
    end)
  end

  def disable(scope) when is_binary(scope) do
    change(fn settings ->
      policies =
        if scope == "", do: %{}, else: Map.delete(settings.policies, String.downcase(scope))

      %{settings | policies: policies}
    end)
  end

  defp change(fun) do
    if ServerMode.on?() do
      {:error, ServerMode.text()}
    else
      transaction(fn ->
        case fun.(settings()) do
          {:error, reason} ->
            Repo.rollback(reason)

          settings ->
            Repo.insert!(%{settings | __meta__: %AgentSettings{}.__meta__},
              on_conflict: {:replace, [:profiles, :policies]},
              conflict_target: :workspace
            )

            :ok
        end
      end)
      |> case do
        {:ok, :ok} -> :ok
        error -> error
      end
    end
  end

  defp transaction(fun) do
    Repo.transaction(fn ->
      Repo.query!("select pg_advisory_xact_lock($1)", [@lock])
      fun.()
    end)
  end

  defp known?(repository) do
    is_nil(Workspace.config_error()) and Config.find(Workspace.config(), repository) != nil
  end

  @doc "Preview has no side effects. Only an actual attempt reserves money."
  def preview(request) do
    settings = settings()
    models = Work.setting().models
    attempts = if map_size(models) > 0, do: recent_attempts(request), else: []
    model = Models.choose(models, attempts, request.step, request.kind)
    decision(settings, Map.put(request, :model, model))
  end

  defp recent_attempts(request) do
    repo = String.downcase(request.repository)

    recent =
      Repo.one(
        from r in Run,
          where: fragment("lower(?)", r.repository) == ^repo,
          where: r.number == ^request.number,
          order_by: [desc: is_nil(r.finished_at), desc: r.started_at, desc: r.id],
          limit: 1,
          select: r.id
      )

    if recent do
      Repo.all(
        from a in Attempt,
          where: a.run_id == ^recent,
          order_by: a.position,
          select: %{
            step: a.step,
            kind: a.kind,
            state: a.state,
            old: a.old,
            proof: type(fragment("jsonb_build_object('missing', ?->'missing')", a.proof), :map),
            events:
              fragment(
                "EXISTS (SELECT 1 FROM unnest(?) AS item WHERE item->>'event' NOT IN ('note', 'failed'))",
                a.events
              )
          }
      )
      |> Enum.map(fn row ->
        %{row | events: if(row.events, do: [%{"event" => "result"}], else: [])}
      end)
    else
      []
    end
  end

  defp decision(settings, request, credit \\ 0) do
    workspace = settings.policies[""]
    repository = settings.policies[String.downcase(request.repository)]
    active = workspace != nil
    selected = if active, do: workspace["ids"], else: []
    allowed = if repository, do: Enum.filter(selected, &(&1 in repository["ids"])), else: selected
    budget = if active, do: min(workspace["budget"], (repository || workspace)["budget"])
    {used, pending} = if active, do: used(settings.workspace, request), else: {0, false}
    evidence = if active, do: ProfileEvidence.read(request.node), else: %{}
    known = active and known?(request.repository)
    profiles = settings.profiles
    ids = selected ++ Enum.sort(Map.keys(profiles) -- selected)

    rows =
      for id <- ids, profile = profiles[id] do
        row(profile, request, evidence, id in allowed and known, budget, used - credit, pending)
      end

    choice = Enum.find(rows, &(&1.reasons == []))
    %{active: active, budget: budget, used: used, rows: rows, choice: choice}
  end

  defp row(profile, request, evidence, allowed, budget, used, pending) do
    id = profile["id"]

    model =
      request.model ||
        Enum.find(profile["models"], &match?(%{status: :cli}, evidence[&1])) ||
        hd(profile["models"])

    node = profile["node"]
    reserve = profile["reserve"]
    observation = evidence[model]

    status =
      cond do
        node != request.node -> :unknown
        profile["adapter"] in ~w(antigravity cursor) and node == "local" -> :manual
        profile["adapter"] != "claude-code" or profile["account"] != "default" -> :unknown
        observation != nil -> observation.status
        true -> :unknown
      end

    reasons =
      [
        {not allowed, "Outside the workspace or repository policy."},
        {node != request.node, "Different computer."},
        {request.kind not in profile["actions"], "Action is outside this profile."},
        {model not in profile["models"], "Model is outside this profile."},
        {status == :manual and request.kind != "inspect", adapter_reason(profile["adapter"])},
        {status == :missing_access, "The account or model has no access."},
        {status == :unknown, unknown_reason(profile, observation)},
        {pending, "An open attempt has no reserve."},
        {request.kind != "inspect" and budget != nil and used + reserve > budget,
         "The ticket budget is too low."}
      ]
      |> Enum.filter(&elem(&1, 0))
      |> Enum.map(&elem(&1, 1))

    %{
      id: id,
      model: model,
      node: node,
      reserve: reserve,
      status: status,
      reasons: reasons,
      at: if(status in [:cli, :missing_access], do: observation.at)
    }
  end

  defp unknown_reason(%{"node" => "guest:" <> _}, _),
    do: "Guest inventory does not confirm a runner."

  defp unknown_reason(%{"adapter" => adapter}, _) when adapter != "claude-code",
    do: adapter_reason(adapter)

  defp unknown_reason(%{"account" => account}, _) when account != "default",
    do: "Only the default account can run a step."

  defp unknown_reason(_, nil), do: "No recent result for this model on this computer."
  defp unknown_reason(_, _), do: "The last result did not confirm this model."

  # Keep charges for old attempts and for earlier runs of this ticket.
  defp used(workspace, request) do
    repository = String.downcase(request.repository)

    query =
      from a in Attempt,
        join: r in Run,
        on: r.id == a.run_id,
        left_join: b in Reservation,
        on: b.attempt_id == a.id,
        where: is_nil(b.workspace) or b.workspace == ^workspace,
        where: a.kind in ["claude", "fix"] and fragment("lower(?)", r.repository) == ^repository,
        where: r.number == ^request.number,
        select: {a.cost, a.finished_at, b.cents}

    Repo.all(query)
    |> Enum.reduce({0, false}, fn {cost, ended, reserved}, {total, pending} ->
      cents =
        cost
        |> Decimal.from_float()
        |> Decimal.mult(100)
        |> Decimal.round(0, :ceiling)
        |> Decimal.to_integer()

      charge = if ended, do: cents, else: max(cents, reserved || 0)
      {total + charge, pending or (is_nil(ended) and is_nil(reserved))}
    end)
  end

  @doc "Insert the attempt and its reserve together. The caller has already checked K23."
  def start(run, attempts, step, kind, fields) when kind in ["claude", "fix"] do
    if ServerMode.on?() do
      {:error, {:profile, ServerMode.text()}}
    else
      transaction(fn ->
        settings = settings()
        if settings.policies[""] && stale?(run, attempts), do: Repo.rollback(:exists)
        request = request(run, step, kind, fields[:asked_model])
        choice = if settings.policies[""], do: decision(settings, request).choice
        if settings.policies[""] && !choice, do: Repo.rollback({:profile, @blocked})
        fields = if choice, do: Keyword.put(fields, :asked_model, choice.model), else: fields

        case Attempts.start(run, attempts, step, kind, fields) do
          {:ok, attempt} ->
            if choice do
              Repo.insert!(%Reservation{
                attempt_id: attempt.id,
                workspace: settings.workspace,
                profile_id: choice.id,
                model: choice.model,
                node: choice.node,
                cents: choice.reserve
              })
            end

            attempt

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end)
    end
  end

  def start(run, attempts, step, kind, fields),
    do: Attempts.start(run, attempts, step, kind, fields)

  defp stale?(run, attempts) do
    current = Repo.get(Run, run.id)

    current == nil or current.finished_at != nil or
      Repo.aggregate(from(a in Attempt, where: a.run_id == ^run.id), :count) != length(attempts)
  end

  @doc "An open attempt must still have its original profile. A resume never changes accounts."
  def check(_run, %{kind: kind}, _how) when kind not in ["claude", "fix"], do: :ok

  def check(run, attempt, how) do
    settings = settings()
    reservation = Repo.get(Reservation, attempt.id)

    cond do
      ServerMode.on?() -> {:error, ServerMode.text()}
      is_nil(reservation) and is_nil(settings.policies[""]) -> :ok
      is_nil(reservation) or is_nil(settings.policies[""]) -> {:error, @changed}
      reservation.workspace != settings.workspace -> {:error, @changed}
      true -> check_reserved(settings, run, attempt, reservation, how)
    end
  end

  defp check_reserved(settings, run, attempt, reservation, how) do
    profile = settings.profiles[reservation.profile_id]
    request = request(run, attempt.step, attempt.kind, attempt.asked_model)
    preview = decision(settings, request, reservation.cents)
    row = Enum.find(preview.rows, &(&1.id == reservation.profile_id))

    if row && row.reasons == [] && row.status == :cli && row.model == reservation.model &&
         row.node == reservation.node && row.reserve == reservation.cents &&
         (how != "resume" or profile["resume"] == "same") &&
         preview.used <= preview.budget && request.model == reservation.model do
      :ok
    else
      {:error, @changed}
    end
  end

  defp request(run, step, kind, model) do
    node = if run.server, do: "rex:" <> run.server, else: "local"

    %{
      repository: run.repository,
      number: run.number,
      node: node,
      step: step,
      kind: kind,
      model: model
    }
  end
end
