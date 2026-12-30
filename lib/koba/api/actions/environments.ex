defmodule Koba.Api.Actions.Environments do
  @moduledoc """
  The actions of the environments: the fixed messages create, sleep, wake, and remove. See
  `docs/specs/k118-machine-for-each-ticket.md`.
  """

  alias Koba.Sandbox.Machines
  alias Koba.Work.Environment

  def create(%{"repository" => repository, "number" => number}) do
    case Machines.create(repository, number) do
      {:ok, row} -> {:ok, line(row)}
      {:error, text} -> {:error, "not_done", text}
    end
  end

  def sleep(%{"environment" => slot}), do: changed(Machines.sleep(slot))
  def wake(%{"environment" => slot}), do: changed(Machines.wake(slot))

  def remove(%{"environment" => slot} = fields) do
    if fields["confirm"] == true do
      case Machines.remove(slot) do
        :ok -> {:ok, %{environment: slot, removed: true}}
        {:error, text} -> {:error, "not_done", text}
      end
    else
      confirm(
        "This removes the machine with its disk. Work that is only in the machine goes away."
      )
    end
  end

  @doc "A temporary folder or a machine that has no line. A name with `koba-` is a machine."
  def leftover_remove(%{"leftover" => name} = fields) do
    cond do
      fields["confirm"] != true ->
        confirm("This removes a folder or a machine that belongs to no ticket.")

      String.starts_with?(name, "koba-") ->
        case Machines.remove_leftover(name) do
          :ok -> {:ok, %{leftover: name, removed: true}}
          {:error, text} -> {:error, "not_done", text}
        end

      true ->
        case Environment.remove_leftover(name) do
          {:ok, bytes} -> {:ok, %{leftover: name, removed: true, recovered_bytes: bytes}}
          {:error, text} -> {:error, "not_done", text}
        end
    end
  end

  def image_remove(%{"image" => name} = fields) do
    if fields["confirm"] == true do
      case Koba.Sandbox.Images.remove(name) do
        {:ok, bytes} -> {:ok, %{image: name, removed: true, recovered_bytes: bytes}}
        {:error, text} -> {:error, "not_done", text}
      end
    else
      confirm("This removes the prepared image. The next step that needs it builds it again.")
    end
  end

  @doc "Saves only the fields of the request, and gives all settings of the machines."
  def settings(fields) do
    names = %{
      "checks" => :checks_place,
      "memory_reserve" => :machine_memory_reserve,
      "disk_reserve" => :machine_disk_reserve,
      "idle" => :machine_idle
    }

    changes = for {name, value} <- fields, key = names[name], do: {key, to_value(value)}
    if changes != [], do: :ok = Koba.Work.save_setting(changes)
    {:ok, Machines.settings()}
  end

  defp to_value(value) when is_atom(value) and not is_boolean(value), do: to_string(value)
  defp to_value(value), do: value

  defp changed({:ok, row}), do: {:ok, line(row)}
  defp changed({:error, text}), do: {:error, "not_done", text}

  defp line(row) do
    %{
      environment: row.slot,
      repository: row.repository,
      number: row.number,
      engine: row.engine,
      machine: Machines.machine(row),
      state: row.state
    }
  end

  defp confirm(text),
    do: {:error, "needs_confirm", text <> " Ask the person, and then use confirm."}
end
