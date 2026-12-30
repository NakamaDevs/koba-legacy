defmodule Koba.Inspection.Rex do
  @moduledoc """
  Read bounded Rex metadata for a ticket. See K76.

  The caller must load the run and attempt from trusted ticket storage. This function does not
  authenticate a person, node or Rex server. It does not capture terminal text or send input.
  """
  alias Koba.Control.Preview
  alias Koba.Work.{Attempt, RexScope, Run}
  alias Koba.Workspaces.Registry

  @scope ~w(workspace_id version node)a
  @id ~r/\A[A-Za-z0-9][A-Za-z0-9:_-]{0,159}\z/

  def probe(registry, scope, run, attempt, adapter \\ Koba.Work.Rex)

  def probe(registry, scope, %Run{} = run, %Attempt{} = attempt, adapter)
      when is_map(scope) and is_atom(adapter) do
    request = %{
      workspace_id: scope[:workspace_id],
      version: scope[:version],
      node: scope[:node],
      repository: run.repository,
      number: run.number,
      action: "read"
    }

    with true <- Enum.sort(Map.keys(scope)) == Enum.sort(@scope),
         true <- run.place == "rex" and run.mode == "steps" and attempt.run_id == run.id,
         true <- location_matches?(scope, run, attempt),
         true <-
           Enum.all?([run.id, attempt.id, run.session, attempt.window, attempt.block], &id?/1),
         {:ok, %{policy_allows: true}} <- Preview.check(registry, request),
         {:ok, snapshot} <- Registry.pin(registry, scope.workspace_id),
         true <- snapshot.policy["rex_target"] == scope.node and server?(run.server, scope.node) do
      tabs = bounded(fn -> adapter.open_tabs(%{session: run.session, server: run.server}) end)
      result(scope, run, attempt, tabs, adapter)
    else
      _ -> {:error, :invalid_scope}
    end
  end

  def probe(_, _, _, _, _), do: {:error, :invalid_scope}

  @doc """
  The same read for a run of a workspace that has no registry entry (#146). No policy is saved for such a
  run, so the saved location of the run is the only authority: `RexScope.check/2` reads the workspace
  again, and it refuses when a registry has the repository now, or when the session, the tab or the pane
  is not the saved one.
  """
  def probe_legacy(run, attempt, adapter \\ Koba.Work.Rex)

  def probe_legacy(
        %Run{rex_scope: %{"workspace_id" => id, "version" => version, "node" => node} = saved} =
          run,
        %Attempt{} = attempt,
        adapter
      )
      when is_atom(adapter) do
    scope = %{workspace_id: id, version: version, node: node}

    with true <- is_nil(saved["actions"]) and Enum.all?([id, version, node], &is_binary/1),
         true <- run.place == "rex" and run.mode == "steps" and attempt.run_id == run.id,
         true <-
           Enum.all?([run.id, attempt.id, run.session, attempt.window, attempt.block], &id?/1),
         true <- server?(run.server, node),
         :ok <- RexScope.check(run, attempt) do
      tabs = bounded(fn -> adapter.open_tabs(%{session: run.session, server: run.server}) end)
      result(scope, run, attempt, tabs, adapter)
    else
      _ -> {:error, :invalid_scope}
    end
  end

  def probe_legacy(_, _, _), do: {:error, :invalid_scope}

  defp location_matches?(_scope, %{rex_scope: nil}, _attempt), do: true

  defp location_matches?(scope, run, attempt) do
    Enum.all?(@scope, &(run.rex_scope[Atom.to_string(&1)] == scope[&1])) and
      RexScope.check(run, attempt) == :ok
  end

  defp result(scope, run, attempt, {:ok, tabs}, adapter) when is_list(tabs) do
    if length(tabs) <= 1_000 and Enum.all?(tabs, &id?/1) do
      present? = attempt.window in tabs

      pane =
        if present?,
          do:
            bounded(fn ->
              adapter.state(%{session: run.session, server: run.server, block: attempt.block})
            end),
          else: :unknown

      {:ok,
       response(
         scope,
         run,
         attempt,
         "present",
         if(present?, do: "present", else: "missing"),
         pane(pane)
       )}
    else
      {:ok, response(scope, run, attempt, "unknown", "unknown", "unknown")}
    end
  end

  defp result(scope, run, attempt, _, _),
    do: {:ok, response(scope, run, attempt, "unknown", "unknown", "unknown")}

  defp response(scope, run, attempt, session, tab, pane),
    do: %{
      workspace_id: scope.workspace_id,
      version: scope.version,
      node: scope.node,
      repository: run.repository,
      number: run.number,
      run_id: run.id,
      attempt_id: attempt.id,
      session_id: run.session,
      window_id: attempt.window,
      block_id: attempt.block,
      session: session,
      tab: tab,
      pane: pane,
      source: "reported",
      verified: false
    }

  defp pane(:yes), do: "running"
  defp pane(:ended), do: "ended"
  defp pane(:gone), do: "missing"
  defp pane(_), do: "unknown"
  defp id?(value), do: is_binary(value) and value =~ @id
  defp server?(nil, "local"), do: true
  defp server?(server, node), do: is_binary(server) and server == node and node != "local"

  defp bounded(fun) do
    task =
      Task.async(fn ->
        try do
          fun.()
        rescue
          _ -> :unknown
        catch
          _, _ -> :unknown
        end
      end)

    case Task.yield(task, 3_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> :unknown
    end
  end
end
