defmodule Koba.Work.RexScope do
  @moduledoc "Bind a Rex dispatch to the selected workspace, clone and local executable."
  alias Koba.{Config, ServerMode, Work, Workspace}
  alias Koba.Control.Preview
  alias Koba.Work.Run
  alias Koba.Workspaces.Registry

  @error "The Rex workspace, node or session is different. Inspect the saved location before you continue."

  @doc "The text of a run that waits because its location is different."
  def error, do: @error

  def pin(%Run{place: "rex"} = run) do
    with {:ok, scope} <- identity(run),
         true <- (not run.may_push or allowed?(scope, "push")) || {:error, @error},
         do: {:ok, %{run | rex_scope: scope}}
  end

  def pin(run), do: {:ok, run}

  # Only a saved assignment can authorize a return to a location. Keep legacy
  # records readable. Never infer a different target for a bound run.
  def check(%Run{place: "rex", rex_scope: scope} = run) when is_map(scope) do
    with %Run{} = saved <- Work.get(run.id),
         true <- saved.rex_scope == scope and saved.place == run.place,
         true <- saved.session == run.session and saved.block == run.block,
         true <- saved.may_push == run.may_push and (not run.may_push or allowed?(scope, "push")),
         true <- scope["session"] == run.session and scope["block"] == run.block,
         {:ok, identity} <- identity(run),
         true <- Map.drop(scope, ~w(session block window attempt_id)) == identity do
      :ok
    else
      _ -> {:error, @error}
    end
  end

  def check(%Run{rex_scope: nil}), do: :ok
  def check(_run), do: {:error, @error}

  def check(%Run{rex_scope: scope} = run, attempt)
      when is_map(scope) and not is_nil(attempt.block) do
    with :ok <- check(run),
         true <- attempt.run_id == run.id and attempt.id == scope["attempt_id"],
         true <- attempt.window == scope["window"] and attempt.block == scope["block"] do
      :ok
    else
      _ -> {:error, @error}
    end
  end

  def check(run, _attempt), do: check(run)

  def location(%Run{rex_scope: nil}, session, _window, block, _attempt),
    do: [session: session, block: block]

  def location(run, session, window, block, attempt) do
    scope =
      Map.merge(run.rex_scope, %{
        "session" => session,
        "window" => window,
        "block" => block,
        "attempt_id" => attempt
      })

    [session: session, block: block, rex_scope: scope]
  end

  defp identity(run) do
    root = Path.expand(Application.fetch_env!(:koba, :workspace))
    node = run.server || "local"
    config = Workspace.config()
    path = Work.path(run.repository)
    base = if run.server, do: Work.setting().folders[run.server], else: root

    with false <- ServerMode.on?(),
         true <- node =~ ~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,79}\z/,
         true <- is_binary(path) and match?({:ok, _}, Path.safe_relative(path)),
         true <- is_binary(base) and Path.join(base, path) == run.clone,
         {:ok, host} <- :inet.gethostname(),
         {:ok, workspace, version, actions} <- workspace(run, root, node, path),
         {:ok, target} <- clone_identity(run) do
      {:ok,
       %{
         "workspace_id" => workspace,
         "version" => version,
         "node" => node,
         "actions" => actions,
         "machine" => digest({host, System.user_home(), root}),
         "executable" => executable(),
         "assignment" =>
           digest(
             {run.id, run.repository, run.number, run.mode, run.server, run.clone, run.folder,
              run.branch, target, Config.find(config, run.repository),
              Application.get_env(:koba, :session_prefix, "")}
           )
       }}
    else
      _ -> {:error, @error}
    end
  end

  defp clone_identity(%{server: nil, clone: path}) do
    with {:ok, %{type: :directory} = stat} <- File.lstat(path),
         do: {:ok, {stat.major_device, stat.inode}}
  end

  # A named legacy server has a selected label only, never a local device witness.
  defp clone_identity(%{server: server}), do: {:ok, {:named, server}}

  defp executable do
    program = Application.get_env(:koba, :rex, "rex")

    with path when is_binary(path) <- System.find_executable(program),
         {:ok, %{type: :regular} = stat} <- File.stat(path, time: :posix) do
      digest({path, stat.major_device, stat.inode, stat.size, stat.mtime, stat.ctime})
    else
      _ -> nil
    end
  end

  defp workspace(run, root, node, path) do
    case Registry.load(Registry.path(root)) do
      {:error, :not_found} ->
        legacy(run, root)

      {:ok, registry} ->
        matches =
          for workspace <- registry["workspaces"],
              data = workspace["versions"][workspace["current"]],
              is_map(data),
              entry <- data["repositories"],
              String.downcase(entry["repository"]) == String.downcase(run.repository),
              do: {workspace["id"], data, entry}

        case matches do
          [] -> legacy(run, root)
          entries -> registered(registry, entries, run, node, path)
        end

      _ ->
        {:error, @error}
    end
  end

  defp legacy(run, root) do
    entry = Config.find(Workspace.config(), run.repository)
    {:ok, Registry.legacy_id(root), digest({entry, run.clone}), nil}
  end

  defp registered(registry, entries, run, node, path) do
    matches =
      for {id, data, entry} <- entries,
          binding <- data["roots"],
          binding["name"] == entry["root"] and binding["node"] == node,
          (entry["path"] || path) == path and Path.join(binding["path"], path) == run.clone,
          do: id

    with [id] <- matches,
         {:ok, snapshot} <- Registry.pin(registry, id),
         true <- snapshot.policy["rex_target"] == node,
         request = %{
           workspace_id: id,
           version: snapshot.version,
           node: node,
           repository: run.repository,
           number: run.number,
           action: "work"
         },
         {:ok, %{policy_allows: true}} <- Preview.check(registry, request) do
      {:ok, id, snapshot.version, snapshot.policy["allowed_actions"]}
    else
      _ -> {:error, @error}
    end
  end

  def permit(%Run{rex_scope: scope} = run, action) do
    with :ok <- check(run), true <- allowed?(scope, action) || {:error, @error}, do: :ok
  end

  def permit_program(run, 12, programs) do
    with :ok <- permit(run, "push") do
      if Enum.all?(programs, &(elem(&1, 1) == "koba:push-main")),
        do: :ok,
        else: permit(run, "merge")
    end
  end

  def permit_program(run, 16, _), do: permit(run, "release")
  def permit_program(run, 17, _), do: permit(run, "deploy")
  def permit_program(_run, _step, _), do: :ok

  defp allowed?(scope, action) do
    is_nil(scope) or is_nil(scope["actions"]) or action in scope["actions"]
  end

  defp digest(value) do
    :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
    |> Base.encode16(case: :lower)
  end
end
