defmodule Koba.Computers.Steps do
  @moduledoc """
  The steps that work on another computer: start one, follow it, read its result, send a text to its
  session, and stop it. See decisions 34 to 38 of `docs/specs/k34-many-computers.md`.

  The server sends only the fixed messages of `Koba.Computers.Message`. No field is a command. The computer
  finds the program of the step in its own clone, and its own file decides if a step can push, merge,
  release, or deploy.

  A lost connection does not stop a step, and it is not a failure. The computer keeps the result and sends
  it until the server confirms it. The server uses each identifier of a result one time. One ticket runs on
  one computer, connected or not.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Computers
  alias Koba.Computers.{Compatibility, Computer, Connections, Message, Step}
  alias Koba.Repo
  alias Koba.Work.{Run, StepsPattern}

  @open ~w(sent working)

  @doc "The steps of a computer, the newest first."
  def list(computer_id, limit \\ 30) do
    Repo.all(
      from s in Step,
        where: s.computer_id == ^computer_id,
        order_by: [desc: s.started_at],
        limit: ^limit
    )
  end

  @doc "The steps of a ticket on all computers, the newest first."
  def of_ticket(repository, ticket, limit \\ 10) do
    Repo.all(
      from s in Step,
        where: fragment("lower(?)", s.repository) == ^String.downcase(repository),
        where: s.ticket == ^to_string(ticket),
        order_by: [desc: s.started_at],
        limit: ^limit
    )
  end

  @doc "The step of a ticket that has no result yet, or nil."
  def active(repository, ticket) do
    Repo.one(
      from s in Step,
        where: fragment("lower(?)", s.repository) == ^String.downcase(repository),
        where: s.ticket == ^to_string(ticket) and is_nil(s.finished_at)
    )
  end

  def get(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get(Step, id)
      :error -> nil
    end
  end

  @doc "`:ok`, or why the computer of the server cannot start this ticket now."
  def free(repository, ticket) do
    case active(repository, ticket) do
      nil ->
        :ok

      step ->
        {:error,
         "This ticket works on the computer #{step.computer_name}, in the step #{step.step}. One ticket runs " <>
           "on one computer. Stop that step first, or wait for its result."}
    end
  end

  @doc "The names of the steps that a form can offer. A repository can have more names in its own file."
  def names, do: Enum.map(StepsPattern.list("application"), & &1["name"])

  @doc "The branch that a form proposes for a ticket."
  def branch(ticket) do
    name = if ticket =~ ~r/\A\d+\z/, do: "GH-#{ticket}", else: ticket
    "feat/#{name}"
  end

  ## Start

  @doc """
  Starts a step of a ticket in a clone of this computer. `fields` has `"folder"`, `"ticket"`, `"step"`,
  and optionally `"branch"` and `"text"`. A text makes the step a session of Claude when the repository
  names no program for it.

  A computer that is not connected gets the step at its next connection, and the page says which computer
  the step waits for.
  """
  def start(%Computer{} = computer, fields, by \\ "owner") do
    ticket = String.trim(to_string(fields["ticket"] || ""))
    branch = blank(fields["branch"]) || branch(ticket)
    text = blank(fields["text"])

    clone =
      Enum.find(
        (computer.state && computer.state.clones) || [],
        &(&1["folder"] == fields["folder"])
      )

    now = DateTime.utc_now()

    cond do
      clone == nil ->
        {:error,
         "The computer #{computer.name} has no clone with this name. Read its state again."}

      clone["repository"] == nil ->
        {:error, "Koba does not know the repository of this clone, so it cannot know the ticket."}

      not Message.ticket?(ticket) ->
        {:error, "Write the number of the ticket, such as 7 or APP-7."}

      not Message.step?(to_string(fields["step"])) ->
        {:error, "Write the name of the step, such as checks."}

      not Message.branch?(branch) ->
        {:error, "This is not the name of a branch."}

      text != nil and byte_size(text) > 12_000 ->
        {:error, "The text is too long. The limit is 12,000 bytes."}

      here?(clone["repository"], ticket) ->
        {:error,
         "An agent already works on this ticket on the computer of the server. One ticket runs on one " <>
           "computer."}

      true ->
        %Step{
          computer_id: computer.id,
          computer_name: computer.name,
          repository: clone["repository"],
          ticket: ticket,
          folder: clone["folder"],
          branch: branch,
          step: fields["step"],
          text: text,
          started_by: by,
          started_at: now,
          changed_at: now
        }
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.unique_constraint(:ticket, name: :computer_steps_active)
        |> Repo.insert()
        |> case do
          {:ok, step} ->
            Computers.broadcast(:computers_changed)
            {:ok, step, send_start(computer, step)}

          {:error, _} ->
            {:error, elem(free(clone["repository"], ticket), 1)}
        end
    end
  end

  defp here?(repository, ticket) do
    Repo.exists?(
      from r in Run,
        where: is_nil(r.finished_at) and r.number == ^ticket,
        where: fragment("lower(?)", r.repository) == ^String.downcase(repository)
    )
  end

  # `:sent`, or why the step waits.
  defp send_start(computer, step) do
    fields = %{
      id: step.id,
      folder: step.folder,
      ticket: step.ticket,
      branch: step.branch,
      step: step.step,
      text: step.text
    }

    case Compatibility.ask(computer, "start_step", fields) do
      :ok -> :sent
      {:error, :not_connected} -> {:waits, wait_text(step)}
      {:error, {:incompatible, text}} -> {:waits, text}
    end
  end

  @doc "The words for a step that the computer does not have yet."
  def wait_text(step),
    do: "The step waits for the computer #{step.computer_name}, which is not connected."

  @doc "The fields of each step that the computer must get at its connection."
  def pending(computer_id) do
    steps = Repo.all(from s in Step, where: s.computer_id == ^computer_id and s.state in @open)

    for step <- steps do
      if step.state == "sent",
        do:
          {"start_step",
           %{
             id: step.id,
             folder: step.folder,
             ticket: step.ticket,
             branch: step.branch,
             step: step.step,
             text: step.text
           }},
        else: {"follow_step", %{id: step.id}}
    end
  end

  ## Follow, text, and stop

  @doc "Asks the computer for the state and the last lines of a step."
  def follow(%Step{} = step), do: ask(step, "follow_step", %{id: step.id})

  @doc "Sends a text of the owner to the session of a step. A program has no session, and the computer says so."
  def text(%Step{} = step, text) do
    text = String.trim(to_string(text))

    cond do
      text == "" -> {:error, "Write the text first."}
      byte_size(text) > 4_000 -> {:error, "The text is too long. The limit is 4,000 bytes."}
      step.finished_at -> {:error, "This step ended, so it has no session now."}
      true -> ask(step, "step_text", %{id: step.id, text: text})
    end
  end

  @doc """
  Stops a step. A step that the computer does not have yet ends here. For a step that works, the computer
  must be connected, because only it can stop the program.
  """
  def stop(%Step{finished_at: nil, state: "sent"} = step) do
    finish(step,
      state: "stopped",
      summary: "The owner stopped the step before the computer got it."
    )

    :ok
  end

  def stop(%Step{finished_at: nil} = step), do: ask(step, "stop_step", %{id: step.id})
  def stop(_step), do: {:error, "This step ended already."}

  defp ask(step, name, fields) do
    case Computers.get(step.computer_id) do
      nil ->
        {:error, "The computer #{step.computer_name} is removed."}

      computer ->
        case Compatibility.ask(computer, name, fields) do
          :ok ->
            :ok

          {:error, :not_connected} ->
            {:error,
             "The computer #{step.computer_name} is not connected. The step goes on there, and its " <>
               "result comes after the connection."}

          {:error, {:incompatible, text}} ->
            {:error, text}
        end
    end
  end

  ## From the computer

  @doc "Saves what a step does now. A message for a step of another computer changes nothing."
  def progress(computer_id, id, %{state: state, lines: lines}) do
    with %Step{computer_id: ^computer_id, finished_at: nil} = step <- get(id) do
      change(step, state: if(state == "working", do: "working", else: step.state), lines: lines)
    end

    :ok
  end

  @doc """
  Saves the result of a step. The same identifier of a result changes nothing the second time, and the
  answer is the same, so the computer can stop sending it. Gives `:ok` when the computer can forget the
  result, and `:unknown` for a step that this server does not have.
  """
  def result(computer_id, id, %{result: result} = fields) do
    {:ok, answer} =
      Repo.transaction(fn ->
        step =
          case Ecto.UUID.cast(id) do
            {:ok, id} -> Repo.one(from s in Step, where: s.id == ^id, lock: "FOR UPDATE")
            :error -> nil
          end

        cond do
          step == nil or step.computer_id != computer_id -> :unknown
          # The same result came again, or the owner already ended a step that the computer then did.
          step.result == result -> :ok
          step.result != nil -> :ok
          true -> save_result(step, fields)
        end
      end)

    if answer == :saved do
      Computers.broadcast(:computers_changed)
      Koba.Work.broadcast()
      :ok
    else
      answer
    end
  end

  defp save_result(step, fields) do
    now = DateTime.utc_now()

    step
    |> Ecto.Changeset.change(
      state: fields.state,
      status: fields.status,
      summary: fields.summary,
      commit: fields.commit,
      action: fields.action,
      result: fields.result,
      changed_at: now,
      finished_at: step.finished_at || now
    )
    |> Repo.update!()

    :saved
  end

  @doc "The computer does not do a step, for example because its own file forbids the action."
  def refused(computer_id, id, reason) do
    with %Step{computer_id: ^computer_id, finished_at: nil} = step <- id && get(id) do
      if reason in ~w(no_session unknown_message wrong_message),
        # The step itself goes on. Only one request about it was refused.
        do: change(step, reason: reason),
        else: finish(step, state: "refused", reason: reason, summary: reason_text(reason))
    end

    :ok
  end

  @doc "The words for a reason of the computer."
  def reason_text("forbidden_action"),
    do:
      "The file of the computer forbids what this step does: a push, a merge, a release, or a deploy."

  def reason_text("busy"), do: "The computer already works on this ticket."
  def reason_text("unknown_folder"), do: "The computer does not find this clone now."
  def reason_text("unknown_step"), do: "The computer does not know this step."
  def reason_text("no_session"), do: "This step has no session that can get a text."

  def reason_text("no_program"),
    do:
      "The repository names no task of mise for this step in its default branch, and the step has no text for " <>
        "a session of Claude."

  def reason_text("worktree_failed"),
    do: "The computer could not make the worktree of the ticket."

  def reason_text("file_error"), do: "A file of the computer or of the repository has an error."
  def reason_text(_), do: "The computer refused the request."

  @doc "The state of a step in words. A computer that is not connected is not a failure."
  def state_text(%Step{state: "sent"} = step, _connected?), do: wait_text(step)

  def state_text(%Step{state: "working"} = step, false) do
    since = connection_time(step.computer_id)

    "Not connected since #{since}. The step goes on at the computer #{step.computer_name}, and its " <>
      "result comes after the connection."
  end

  def state_text(%Step{state: "working"} = step, true),
    do: "The step works on the computer #{step.computer_name}."

  def state_text(%Step{state: "done"}, _), do: "The step is done."
  def state_text(%Step{state: "failed"}, _), do: "The step failed."
  def state_text(%Step{state: "stopped"}, _), do: "The step was stopped."

  def state_text(%Step{state: "lost"}, _),
    do: "The connector started again while the step worked, so the step has no result."

  def state_text(%Step{state: "refused"}, _), do: "The computer refused the step."

  defp connection_time(computer_id) do
    case Repo.one(from c in Computer, where: c.id == ^computer_id, select: c.last_seen_at) do
      nil -> "a time that Koba does not know"
      time -> Calendar.strftime(time, "%Y-%m-%d %H:%M UTC")
    end
  end

  @doc "If the computer of a step is connected now."
  def connected?(%Step{computer_id: id}), do: id in Connections.list()

  defp finish(step, changes),
    do: change(step, Keyword.put(changes, :finished_at, DateTime.utc_now()))

  defp change(step, changes) do
    step
    |> Ecto.Changeset.change(Keyword.put(changes, :changed_at, DateTime.utc_now()))
    |> Repo.update!()

    Computers.broadcast(:computers_changed)
  end

  defp blank(nil), do: nil

  defp blank(text) do
    case String.trim(to_string(text)) do
      "" -> nil
      text -> text
    end
  end
end
