defmodule Koba.Connector.Work do
  @moduledoc """
  Does the steps that the server asks for on this computer. See decisions 34 to 38 of
  `docs/specs/k34-many-computers.md`, and `Koba.Computers.Steps` for the side of the server.

  The server never sends a command. This process finds the program of a step in the default branch of the
  clone on this computer: `.koba/steps.json`, or the line `Program:` of `.koba/steps/`. It starts only a
  task of mise, or a session of Claude Code with the text of the server. `forbid` in
  `~/.koba/connector.json` names what no step can do here: push, merge, release, or deploy.

  A step does not need the connection. Its result is in `~/.koba/connector-steps/ID/result.json` with an
  identifier, and the owner of this process sends it until the server confirms it.

  The owner gets `{:work, name, fields}` for each message that it must send to the server.
  """
  use GenServer

  require Logger

  alias Koba.{Command, PrivateFile}
  alias Koba.Connector.{Settings, State}
  alias Koba.Work.{StepsFile, StepsList, StepsPattern}

  # In milliseconds: between two sends of a result without a confirmation, and of the last lines.
  @again 30_000
  @lines 5_000
  # In seconds: the longest time of one program or one turn of Claude.
  @limit 7_200
  # How long a confirmed result stays on this computer.
  @keep 7 * 86_400

  def start_link(home, owner, options \\ []),
    do: GenServer.start_link(__MODULE__, {home, owner, Map.new(options)})

  @doc "The server asks for a step. The answer comes as a message `step`, `result`, or `refused`."
  def start(work, id, fields), do: GenServer.cast(work, {:start, id, fields})
  def follow(work, id), do: GenServer.cast(work, {:follow, id})
  def stop(work, id), do: GenServer.cast(work, {:stop, id})
  def text(work, id, text), do: GenServer.cast(work, {:text, id, text})

  @doc "The server has this result, so this computer sends it no more."
  def saved(work, result), do: GenServer.cast(work, {:saved, result})

  @doc "Sends each result that the server did not confirm. The owner calls this after each connection."
  def resend(work), do: GenServer.cast(work, :resend)

  @impl true
  def init({home, owner, options}) do
    Process.flag(:trap_exit, true)

    state = %{
      home: home,
      owner: owner,
      again: options[:again] || @again,
      limit: options[:limit] || @limit,
      # The steps that work now: the task, the request, and the last lines.
      steps: %{}
    }

    lost(state)
    prune(state)
    Process.send_after(self(), :again, state.again)
    {:ok, state}
  end

  ## The requests

  @impl true
  def handle_cast({:start, id, fields}, state) do
    cond do
      # The server sent the same step again, for example after a new connection.
      File.exists?(file(state, id, "result.json")) ->
        send_result(state, id)
        {:noreply, state}

      is_map_key(state.steps, id) ->
        tell_step(state, id)
        {:noreply, state}

      busy?(state, fields) ->
        {:noreply, refuse(state, id, "busy")}

      true ->
        case prepare(state, fields) do
          {:ok, plan} -> {:noreply, begin(state, id, fields, plan)}
          {:error, reason} -> {:noreply, refuse(state, id, reason)}
        end
    end
  end

  def handle_cast({:follow, id}, state) do
    cond do
      is_map_key(state.steps, id) -> tell_step(state, id)
      File.exists?(file(state, id, "result.json")) -> send_result(state, id)
      true -> refuse(state, id, "unknown_step")
    end

    {:noreply, state}
  end

  def handle_cast({:stop, id}, state) do
    case state.steps[id] do
      nil ->
        if File.exists?(file(state, id, "result.json")),
          do: send_result(state, id),
          else: refuse(state, id, "unknown_step")

        {:noreply, state}

      step ->
        # The end of the task also ends its program.
        Task.shutdown(step.task, :brutal_kill)

        finish(state, id, %{state: "stopped", status: nil, summary: "The owner stopped the step."})
    end
  end

  def handle_cast({:text, id, text}, state) do
    case state.steps[id] do
      %{plan: %{kind: :claude}} ->
        # The session gets the text when its present turn ends.
        File.write!(file(state, id, "texts"), Jason.encode!(text) <> "\n", [:append])
        {:noreply, state}

      %{} ->
        {:noreply, refuse(state, id, "no_session")}

      nil ->
        {:noreply, refuse(state, id, "unknown_step")}
    end
  end

  def handle_cast({:saved, result}, state) do
    for id <- ids(state),
        match?(%{"result" => ^result}, read_result(state, id)),
        do: File.write(file(state, id, "saved"), "")

    {:noreply, state}
  end

  def handle_cast(:resend, state) do
    send_all(state)
    {:noreply, state}
  end

  @impl true
  def handle_info(:again, state) do
    Process.send_after(self(), :again, state.again)
    send_all(state)
    {:noreply, state}
  end

  def handle_info({:lines, id, lines}, state) do
    if is_map_key(state.steps, id) do
      state = put_in(state.steps[id].lines, lines)
      tell_step(state, id)
      {:noreply, state}
    else
      {:noreply, state}
    end
  end

  # The task ended with its result.
  def handle_info({ref, result}, state) when is_reference(ref) do
    case Enum.find(state.steps, fn {_id, step} -> step.task.ref == ref end) do
      {id, _step} ->
        Process.demonitor(ref, [:flush])
        finish(state, id, result)

      nil ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Enum.find(state.steps, fn {_id, step} -> step.task.ref == ref end) do
      {id, _step} ->
        finish(state, id, %{
          state: "failed",
          status: nil,
          summary: "The step ended with an error of Koba."
        })

      nil ->
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  ## Before the start: no program starts here

  # A second step of the same ticket in the same clone would use the same worktree.
  defp busy?(state, fields) do
    Enum.any?(state.steps, fn {_id, step} ->
      step.request.folder == fields.folder and step.request.ticket == fields.ticket
    end)
  end

  defp prepare(state, fields) do
    with {:ok, settings} <- settings(state),
         clone when is_binary(clone) <-
           State.path(settings, fields.folder) || {:error, "unknown_folder"},
         {:ok, ref} <- default_ref(clone),
         {:ok, plan} <- plan(clone, ref, fields),
         :ok <- permitted(plan, settings.forbid) do
      {:ok, Map.merge(plan, %{clone: clone, ref: ref})}
    end
  end

  defp settings(state) do
    case Settings.read(state.home) do
      {:ok, settings} ->
        {:ok, settings}

      {:error, text} ->
        Logger.error(text)
        {:error, "file_error"}
    end
  end

  defp default_ref(clone) do
    case git(clone, ~w(symbolic-ref -q refs/remotes/origin/HEAD)) do
      {text, 0} -> {:ok, String.trim(text)}
      _ -> first_ref(clone, ~w(refs/remotes/origin/main refs/remotes/origin/master))
    end
  end

  defp first_ref(_clone, []), do: {:error, "file_error"}

  defp first_ref(clone, [ref | others]) do
    case git(clone, ["rev-parse", "--verify", "--quiet", ref <> "^{commit}"]) do
      {_, 0} -> {:ok, ref}
      _ -> first_ref(clone, others)
    end
  end

  # What this step runs: a task of mise that the repository names, or a session of Claude with the text.
  defp plan(clone, ref, fields) do
    with {:ok, program} <- program(clone, ref, fields.step) do
      cond do
        program != nil and StepsFile.task?(program) ->
          {:ok, %{kind: :program, program: program, action: action(fields.step, program)}}

        # A program of another kind, such as `koba:release`, needs the server. It never starts here.
        program != nil ->
          {:error, "no_program"}

        is_binary(fields.text) and fields.text != "" ->
          {:ok, %{kind: :claude, program: nil, action: action(fields.step, "")}}

        true ->
          {:error, "no_program"}
      end
    end
  end

  # The program of a step in the default branch: `.koba/steps.json` first, and then the Markdown file.
  defp program(clone, ref, step) do
    case git(clone, ["show", "#{ref}:.koba/steps.json"]) do
      {text, 0} ->
        with {:ok, file} <- StepsFile.parse(text, ".koba/steps.json"),
             {:ok, list, _pattern} <-
               StepsList.build([{".koba/steps.json", "", file}], texts(clone, ref)) do
          case Enum.find(list, &(&1["name"] == step)) do
            nil -> {:error, "unknown_step"}
            %{"program" => "" <> program} -> {:ok, program}
            _ -> {:ok, markdown(clone, ref, step)}
          end
        else
          _ -> {:error, "file_error"}
        end

      _ ->
        if StepsPattern.number(step),
          do: {:ok, markdown(clone, ref, step)},
          else: {:error, "unknown_step"}
    end
  end

  defp texts(clone, ref) do
    case git(clone, ["ls-tree", "--name-only", ref, ".koba/steps/"]) do
      {text, 0} ->
        for path <- String.split(text, "\n", trim: true),
            String.ends_with?(path, ".md"),
            into: %{},
            do: {{"", Path.basename(path, ".md")}, {path, fn -> show(clone, ref, path) end}}

      _ ->
        %{}
    end
  end

  defp markdown(clone, ref, step) do
    number = StepsPattern.number(step)

    names =
      [step] ++ if(number, do: [number |> to_string() |> String.pad_leading(2, "0")], else: [])

    Enum.find_value(names, fn name ->
      case show(clone, ref, ".koba/steps/#{name}.md") do
        "Program:" <> rest -> rest |> String.split("\n", parts: 2) |> hd() |> String.trim()
        _ -> nil
      end
    end)
  end

  defp show(clone, ref, path) do
    case git(clone, ["show", "#{ref}:#{path}"]) do
      {text, 0} -> String.trim(text)
      _ -> ""
    end
  end

  # What the step does outside, by its name and by its program, or nil.
  defp action(step, program) do
    name = step |> String.split(":") |> List.last()

    cond do
      name == "push" -> "push"
      name == "release" or program =~ ~r/\b(release|publish)\b/ -> "release"
      name == "deploy" or program =~ ~r/\bdeploy\b/ -> "deploy"
      program =~ ~r/\bmerge\b/ -> "merge"
      program =~ ~r/\bpush\b/ -> "push"
      true -> nil
    end
  end

  # A push of a ticket can also merge, so a computer that forbids one of them refuses the step.
  defp permitted(%{action: nil}, _forbid), do: :ok

  defp permitted(%{action: action}, forbid) do
    needs = if action in ~w(push merge), do: ~w(push merge), else: [action]
    if Enum.any?(needs, &(&1 in forbid)), do: {:error, "forbidden_action"}, else: :ok
  end

  ## The work

  defp begin(state, id, fields, plan) do
    folder = folder(state, id)
    File.mkdir_p!(folder)
    File.chmod(Path.dirname(folder), 0o700)

    request = Map.take(fields, ~w(folder ticket branch step)a)
    File.write!(file(state, id, "request.json"), Jason.encode!(request))
    if plan.kind == :claude, do: File.write!(file(state, id, "text"), fields.text)

    work = self()
    limit = state.limit
    task = Task.async(fn -> run(id, folder, fields, plan, limit, work) end)
    state = put_in(state.steps[id], %{task: task, request: request, plan: plan, lines: ""})
    tell_step(state, id)
    state
  end

  defp run(id, folder, fields, plan, limit, work) do
    case worktree(plan.clone, plan.ref, fields) do
      {:ok, worktree} ->
        progress = progress(id, work)

        result =
          case plan.kind do
            :program -> program_run(worktree, plan.program, limit, progress)
            :claude -> claude(worktree, folder, nil, Path.join(folder, "text"), limit, progress)
          end

        Map.put(result, :commit, head(worktree))

      {:error, output} ->
        %{state: "failed", status: nil, summary: "Koba could not make the worktree. " <> output}
    end
  end

  # The worktree of the ticket in `.worktrees` of the clone. One that is there stays as it is.
  defp worktree(clone, ref, fields) do
    path = Path.join([clone, ".worktrees", String.downcase(fields.ticket)])

    branch? =
      match?(
        {_, 0},
        git(clone, ["rev-parse", "--verify", "--quiet", "refs/heads/#{fields.branch}"])
      )

    arguments =
      if branch?,
        do: ["worktree", "add", path, fields.branch],
        else: ["worktree", "add", "-b", fields.branch, path, ref]

    if File.dir?(path) do
      {:ok, path}
    else
      case git(clone, arguments) do
        {_, 0} -> {:ok, path}
        {output, _} -> {:error, last(output, 500)}
      end
    end
  end

  defp program_run(worktree, "mise run " <> task, limit, progress) do
    {output, status} =
      Command.run(["mise", "run", task],
        cd: worktree,
        timeout: limit,
        progress: progress,
        env: [{"MISE_YES", "1"}, {"NO_COLOR", "1"}, {"MISE_TRUSTED_CONFIG_PATHS", worktree}]
      )

    %{
      state: if(status == 0, do: "done", else: "failed"),
      status: status,
      summary: last(output, 1_500)
    }
  end

  # One turn of Claude Code, and then one more for each text that the owner sent during it.
  defp claude(worktree, folder, session, input, limit, progress) do
    resume = if session, do: ["--resume", session], else: []

    {output, status} =
      Command.run(["claude", "--print", "--output-format", "json"] ++ resume,
        cd: worktree,
        timeout: limit,
        input: input,
        progress: progress
      )

    answer = answer(output)
    texts = Path.join(folder, "texts")

    with 0 <- status,
         "" <> session <- answer["session_id"],
         {:ok, next} when next != "" <- File.read(texts) do
      File.rm(texts)
      said = next |> String.split("\n", trim: true) |> Enum.map_join("\n\n", &Jason.decode!/1)
      File.write!(Path.join(folder, "text"), said)
      claude(worktree, folder, session, Path.join(folder, "text"), limit, progress)
    else
      _ ->
        %{
          state: if(status == 0 and answer["is_error"] != true, do: "done", else: "failed"),
          status: status,
          summary: last(to_string(answer["result"] || output), 1_500)
        }
    end
  end

  defp answer(output) do
    output
    |> String.split("\n", trim: true)
    |> Enum.reverse()
    |> Enum.find_value(%{}, fn line ->
      case Jason.decode(line) do
        {:ok, %{} = answer} -> answer
        _ -> nil
      end
    end)
  end

  # The last lines go to the server at most every 5 seconds.
  defp progress(id, work) do
    fn output ->
      now = System.monotonic_time(:millisecond)

      if now - (Process.get(:told) || 0) >= @lines do
        Process.put(:told, now)
        send(work, {:lines, id, last(output, 3_000)})
      end
    end
  end

  defp head(worktree) do
    case git(worktree, ~w(rev-parse HEAD)) do
      {text, 0} -> String.trim(text)
      _ -> nil
    end
  end

  ## The results

  defp finish(state, id, result) do
    {step, steps} = Map.pop(state.steps, id)
    state = %{state | steps: steps}

    saved = %{
      "id" => id,
      "result" => PrivateFile.random(),
      "state" => result.state,
      "status" => if(result.status in 0..255, do: result.status),
      "summary" => result.summary,
      "commit" =>
        if(is_binary(result[:commit]) and result[:commit] =~ ~r/\A[0-9a-f]{40,64}\z/,
          do: result[:commit]
        ),
      "action" => (step && result.state == "done" && step.plan.action) || nil
    }

    write_result(state, id, saved)
    send_result(state, id)
    {:noreply, state}
  end

  # A new file and a new name, so a result is complete or not there.
  defp write_result(state, id, result) do
    path = file(state, id, "result.json")
    File.write!(path <> ".new", Jason.encode!(result))
    File.rename!(path <> ".new", path)
  end

  defp read_result(state, id) do
    with {:ok, text} <- File.read(file(state, id, "result.json")),
         {:ok, %{} = result} <- Jason.decode(text) do
      result
    else
      _ -> nil
    end
  end

  defp send_result(state, id) do
    with %{} = result <- read_result(state, id), do: send(state.owner, {:work, "result", result})
  end

  defp send_all(state) do
    for id <- ids(state), not File.exists?(file(state, id, "saved")), do: send_result(state, id)
  end

  defp tell_step(state, id) do
    step = state.steps[id]
    send(state.owner, {:work, "step", %{"id" => id, "state" => "working", "lines" => step.lines}})
  end

  defp refuse(state, id, reason) do
    send(state.owner, {:work, "refused", %{"id" => id, "reason" => reason}})
    state
  end

  # The connector started again during a step. Its program ended with the connector, and nobody knows what
  # it did. The worktree stays.
  defp lost(state) do
    for id <- ids(state),
        File.exists?(file(state, id, "request.json")),
        not File.exists?(file(state, id, "result.json")) do
      write_result(state, id, %{
        "id" => id,
        "result" => PrivateFile.random(),
        "state" => "lost",
        "status" => nil,
        "summary" => "The connector started again while this step worked. Its worktree stays.",
        "commit" => nil,
        "action" => nil
      })
    end
  end

  defp prune(state) do
    now = System.os_time(:second)

    for id <- ids(state),
        {:ok, %{mtime: time}} <- [File.stat(file(state, id, "saved"), time: :posix)],
        now - time > @keep,
        do: File.rm_rf(folder(state, id))
  end

  defp ids(state) do
    case File.ls(root(state)) do
      {:ok, names} -> Enum.filter(names, &(&1 =~ ~r/\A[A-Za-z0-9_-]{1,64}\z/))
      _ -> []
    end
  end

  defp root(state), do: Path.join(state.home, ".koba/connector-steps")
  defp folder(state, id), do: Path.join(root(state), id)
  defp file(state, id, name), do: Path.join(folder(state, id), name)

  # The end of a text as plain lines, without color codes and without a text that looks like a key.
  defp last(text, size) do
    text = text |> Koba.Tasks.Checks.clean() |> String.replace(~r/[\x00-\x08\x0b-\x1f\x7f]/, "")
    size = min(size, byte_size(text))

    text
    |> binary_part(byte_size(text) - size, size)
    |> String.replace_invalid("")
    |> String.trim()
  end

  defp git(folder, arguments),
    do: Command.run(["git", "--no-optional-locks", "-C", folder | arguments], timeout: 120)
end
