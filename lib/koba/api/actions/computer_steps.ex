defmodule Koba.Api.Actions.ComputerSteps do
  @moduledoc """
  The actions for a step on another computer: start it, send a text to its session, and stop it. They do
  what the buttons of the page of a computer do. See `Koba.Computers.Steps`.
  """

  alias Koba.Computers
  alias Koba.Computers.Steps

  def start(%{"computer" => id} = fields) do
    with {:ok, computer} <- computer(id) do
      given = %{
        "folder" => fields["folder"],
        "ticket" => fields["number"],
        "step" => fields["step_name"],
        "branch" => fields["branch"],
        "text" => fields["text"]
      }

      case Steps.start(computer, given, "api") do
        {:ok, step, :sent} -> {:ok, shown(step, "sent")}
        {:ok, step, {:waits, text}} -> {:ok, Map.put(shown(step, "waits"), :text, text)}
        {:error, text} -> {:error, "not_done", text}
      end
    end
  end

  def text(%{"computer_step" => id, "text" => text}) do
    with {:ok, step} <- step(id) do
      case Steps.text(step, text) do
        :ok -> {:ok, shown(step, "text sent")}
        {:error, text} -> {:error, "not_done", text}
      end
    end
  end

  def stop(%{"computer_step" => id}) do
    with {:ok, step} <- step(id) do
      case Steps.stop(step) do
        :ok -> {:ok, shown(step, "stop sent")}
        {:error, text} -> {:error, "not_done", text}
      end
    end
  end

  defp shown(step, state) do
    %{
      computer_step: step.id,
      computer: step.computer_name,
      repository: step.repository,
      number: step.ticket,
      step: step.step,
      state: state
    }
  end

  defp computer(id) do
    case Computers.get(id) do
      nil -> {:error, "not_found", "Koba does not know this ID."}
      computer -> {:ok, computer}
    end
  end

  defp step(id) do
    case Steps.get(id) do
      nil -> {:error, "not_found", "Koba does not know this ID."}
      step -> {:ok, step}
    end
  end
end
