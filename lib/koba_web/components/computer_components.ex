defmodule KobaWeb.ComputerComponents do
  @moduledoc "The parts that both pages of the computers have. See `docs/specs/k34-many-computers.md`."
  use Phoenix.Component
  use SaladUI

  import KobaWeb.CoreComponents, only: [local_time: 1]

  attr :connected?, :boolean, required: true
  attr :computer, :map, required: true

  @doc "If the computer is connected now, or since when it is not."
  def computer_connection(assigns) do
    assigns = assign(assigns, incompatible: Koba.Computers.Compatibility.text(assigns.computer))

    ~H"""
    <p data-connected={to_string(@connected?)} class="flex items-center gap-2 text-sm">
      <span
        class={[
          "size-2 shrink-0 rounded-full",
          if(@connected?, do: "bg-emerald-600", else: "bg-muted-foreground")
        ]}
        aria-hidden="true"
      />
      <span :if={@connected?} class="text-emerald-700 dark:text-emerald-400">Connected</span>
      <span :if={!@connected?} class="text-muted-foreground">
        {if @computer.last_seen_at,
          do: "Not connected since #{local_time(@computer.last_seen_at)}",
          else: "Not connected yet"}
      </span>
    </p>
    <p
      :if={@incompatible}
      data-incompatible
      role="alert"
      class="mt-1 text-sm break-words text-amber-700 dark:text-amber-400"
    >
      {@incompatible}
    </p>
    """
  end

  attr :state, :map, required: true

  @doc "The Rex server of the computer, from its last state."
  def computer_rex(assigns) do
    ~H"""
    <p>
      {case @state.rex do
        "works" -> "The Rex server works."
        "off" -> "The Rex server does not run."
        "not_installed" -> "Rex is not installed."
      end}
    </p>
    """
  end
end
