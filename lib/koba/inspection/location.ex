defmodule Koba.Inspection.Location do
  @moduledoc """
  The saved Rex location of a run, for the page of its ticket. See K76-AC6, K76-AC7 and K73-AC3.

  It reads only records of Koba. It makes no Rex call, and it cannot act. The caller must load the run
  from the ticket.
  """
  alias Koba.Control.Preview
  alias Koba.Work.{Attempts, RexScope, Run}
  alias Koba.Workspaces.Registry

  # The watch looks more often than this while Rex answers.
  @fresh 120

  @doc "The location, its state, and the preview of each action."
  def read(%Run{} = run, now \\ DateTime.utc_now()) do
    attempts = Attempts.list(run)
    attempt = Attempts.tab(attempts)
    registry = registry()

    if saved?(run, attempt) && owned?(run, registry) do
      %{
        state: state(run, attempt, now),
        note: nil,
        computer: if(run.server, do: run.server, else: "This computer"),
        server: run.server || "Local",
        session: run.session,
        block: run.block,
        attempt: attempt && Attempts.label(attempts, attempt),
        seen_at: attempt && attempt.watched_at,
        actions: actions(run, registry)
      }
    else
      unknown(note(run))
    end
  end

  defp unknown(note) do
    actions =
      for name <- Preview.actions(),
          do: %{
            name: name,
            state: :unknown,
            reason: "Koba cannot confirm the location of this run."
          }

    %{
      state: :unknown,
      note: note,
      computer: nil,
      server: nil,
      session: nil,
      block: nil,
      attempt: nil,
      seen_at: nil,
      actions: actions
    }
  end

  defp note(%{place: "rex", rex_scope: %{"session" => "" <> _}}),
    do: "The saved location does not match this ticket, so Koba does not show it."

  defp note(%{place: "rex"}), do: "This run has no saved Rex location."
  defp note(_run), do: "This run does not use Rex."

  # Each saved ID must name this run and its newest tab.
  defp saved?(%{place: "rex", rex_scope: %{} = scope} = run, attempt) do
    is_binary(run.session) and is_binary(run.block) and scope["session"] == run.session and
      scope["block"] == run.block and scope["node"] == (run.server || "local") and
      tab?(scope, run, attempt)
  end

  defp saved?(_run, _attempt), do: false

  # One conversation for all steps has no attempt.
  defp tab?(scope, %{mode: "single"}, nil), do: scope["attempt_id"] == nil
  defp tab?(_scope, _run, nil), do: false

  defp tab?(scope, run, attempt) do
    attempt.run_id == run.id and scope["attempt_id"] == attempt.id and
      scope["window"] == attempt.window and scope["block"] == attempt.block
  end

  # `pin` reads the workspace of the repository as it is now. It refuses also after a change of the
  # policy. Then the saved version must still be in the workspace that has the repository.
  #
  # A workspace has the same ID with a registry entry and without one. Only a scope from the registry
  # has a list of actions. Thus a run of the registry is not of a workspace that has no entry for its
  # repository now, and a run without a registry is not of an entry (K76-AC7).
  defp owned?(%{rex_scope: scope} = run, registry) do
    case RexScope.pin(%{run | may_push: false}) do
      {:ok, %{rex_scope: current}} ->
        is_nil(current["actions"]) == is_nil(scope["actions"]) and
          Enum.all?(~w(workspace_id node machine assignment), &(current[&1] == scope[&1]))

      _ ->
        with {:ok, registry} <- registry,
             {:ok, _} <-
               Registry.ticket(registry, scope["workspace_id"], run.repository, run.number),
             {:ok, saved} <- Registry.version(registry, scope["workspace_id"], scope["version"]) do
          Enum.any?(saved.roots, &(&1["node"] == scope["node"])) and
            Enum.any?(saved.repositories, &same?(&1["repository"], run.repository))
        else
          _ -> false
        end
    end
  end

  defp same?(one, other), do: String.downcase(one) == String.downcase(other)

  # The watch writes `watched_at` only after Rex says that the pane works.
  defp state(_run, nil, _now), do: :unknown
  defp state(_run, %{watched_at: nil}, _now), do: :unknown

  defp state(run, attempt, now) do
    fresh? = DateTime.diff(now, attempt.watched_at) <= @fresh

    if fresh? and is_nil(attempt.unanswered_at) and is_nil(run.finished_at) and
         Attempts.open?(attempt) and RexScope.check(run, attempt) == :ok,
       do: :confirmed,
       else: :stale
  end

  defp actions(run, registry), do: Enum.map(Preview.actions(), &action(&1, run, registry))

  defp action(name, run, {:ok, registry}) do
    request = %{
      workspace_id: run.rex_scope["workspace_id"],
      version: run.rex_scope["version"],
      node: run.rex_scope["node"],
      repository: run.repository,
      number: run.number,
      action: name
    }

    case Preview.check(registry, request) do
      {:ok, %{policy_allows: true}} when name == "push" and not run.may_push ->
        no(name, "This run does not have permission to push.")

      {:ok, %{policy_allows: true}} ->
        %{name: name, state: :available, reason: nil}

      {:ok, %{denied_by: "role"}} ->
        no(name, "Your role in this workspace can only read.")

      {:ok, _} ->
        no(name, "The workspace policy does not allow this action.")

      {:error, :stale} ->
        no(name, "The workspace settings changed after this run started.")

      {:error, :node} ->
        no(name, "The workspace does not use this computer for this repository.")

      {:error, _} ->
        maybe(name, "Koba cannot find this ticket in the workspace settings.")
    end
  end

  defp action(name, _run, {:error, :not_found}),
    do: maybe(name, "No workspace settings are saved, so Koba cannot check this action.")

  defp action(name, _run, _error), do: maybe(name, "Koba cannot read the workspace settings.")

  defp no(name, reason), do: %{name: name, state: :unavailable, reason: reason}
  defp maybe(name, reason), do: %{name: name, state: :unknown, reason: reason}

  defp registry do
    Application.fetch_env!(:koba, :workspace)
    |> Path.expand()
    |> Registry.path()
    |> Registry.load()
  end
end
