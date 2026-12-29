defmodule Koba.Api.Actions.Places do
  @moduledoc "The actions of the notifications and the computers. See `docs/specs/k84-act-through-mcp.md`."

  alias Koba.{Computers, Notices}
  alias Koba.Notices.Discord

  def done(%{"notification" => id}) do
    with {:ok, _notice} <- notice(id) do
      Notices.finish(id)
      {:ok, %{notification: id, state: "done", open: Notices.open_count()}}
    end
  end

  def all_done(_fields) do
    Notices.finish_open()
    {:ok, %{open: Notices.open_count()}}
  end

  def discord(%{"repository" => name, "on" => on?} = fields) do
    project =
      Enum.find(
        Discord.projects(),
        &(String.downcase(&1.repository) == String.downcase(name))
      )

    cond do
      project == nil ->
        {:error, "not_found", "This repository is not in koba.json."}

      on? and fields["confirm"] != true ->
        confirm("Koba then sends each question and each failed run of it to Discord.")

      true ->
        Discord.turn(project.repository, on?)
        {:ok, %{repository: project.repository, on: on?}}
    end
  end

  def again(%{"notification" => id} = fields) do
    with {:ok, notice} <- notice(id) do
      cond do
        notice.message_id == nil ->
          {:error, "not_done", "This notification has no message in Discord."}

        fields["confirm"] != true ->
          confirm("This sends a message to Discord.")

        true ->
          Discord.again(notice.message_id)
          {:ok, %{notification: id, state: "waiting"}}
      end
    end
  end

  def add(%{"name" => name}) do
    case Computers.new_code(name, DateTime.utc_now()) do
      {:ok, code} -> {:ok, %{name: code.name, code: code.text, expires_at: code.expires_at}}
      {:error, text} -> {:error, "not_done", text}
    end
  end

  def read(%{"computer" => id} = fields) do
    with {:ok, computer} <- computer(id) do
      {name, more} =
        if folder = fields["folder"],
          do: {"read_folder", %{folder: folder}},
          else: {"read", %{}}

      fields = Map.put(more, :id, Ecto.UUID.generate())

      case Koba.Computers.Compatibility.ask(computer, name, fields) do
        :ok -> {:ok, %{computer: computer.id, name: computer.name, state: "reads"}}
        {:error, {:incompatible, text}} -> {:error, "not_done", text}
        _ -> {:error, "not_done", "The computer is not connected."}
      end
    end
  end

  def remove(%{"computer" => id} = fields) do
    with {:ok, computer} <- computer(id) do
      if fields["confirm"] == true do
        Computers.remove(computer.id)
        {:ok, %{computer: computer.id, name: computer.name, removed: true}}
      else
        confirm(
          "This removes the computer and its saved state. To add it again, it needs a new code."
        )
      end
    end
  end

  @doc "Ends the record of a recovery that has a start and no end. It starts no repair."
  def recovery_end(%{"computer" => id}) do
    with {:ok, computer} <- computer(id) do
      case Koba.Computers.Recovery.resolve(computer.id) do
        {:ok, record} ->
          {:ok,
           %{computer: computer.id, name: computer.name, record: record["id"], state: "ended"}}

        {:error, :none} ->
          {:error, "not_done", "This computer has no open record of a recovery."}

        {:error, :server_mode} ->
          {:error, "not_done", "A server of Koba keeps no records of recovery."}

        _error ->
          {:error, "not_done", "Koba could not save the end of the record. Try again."}
      end
    end
  end

  defp confirm(text),
    do: {:error, "needs_confirm", text <> " Ask the person, and then use confirm."}

  defp notice(id) do
    case Notices.get(id) do
      nil -> {:error, "not_found", "Koba does not know this ID."}
      notice -> {:ok, notice}
    end
  end

  defp computer(id) do
    case Computers.get(id) do
      nil -> {:error, "not_found", "Koba does not know this ID."}
      computer -> {:ok, computer}
    end
  end
end
