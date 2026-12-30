defmodule KobaWeb.ComputerFilter do
  @moduledoc "The filter for one computer, and the name of the computer on a row (#111)."
  use Phoenix.Component

  alias Koba.Work.Computer

  @doc "A list of the computers. The page gets the event `computer` with the selected name."
  attr :names, :list, required: true
  attr :selected, :string, default: nil

  def computer_filter(assigns) do
    ~H"""
    <form id="computer-filter" phx-change="computer" class="flex flex-wrap items-center gap-2 text-sm">
      <label for="computer-select" class="font-medium">Computer</label>
      <select
        id="computer-select"
        name="computer"
        class="h-11 max-w-full rounded-md border border-input bg-background px-3 text-sm sm:h-9"
      >
        <option value="" selected={@selected == nil}>All computers</option>
        <option :for={name <- @names} value={name} selected={name == @selected}>{name}</option>
      </select>
    </form>
    """
  end

  @doc "The name of the computer of a run, or a name that the page already has."
  attr :run, :map, default: nil
  attr :name, :string, default: nil

  def computer_name(assigns) do
    assigns = assign(assigns, :text, assigns.name || Computer.name(assigns.run))

    ~H"""
    <span data-computer={@text} class="text-xs text-muted-foreground [overflow-wrap:anywhere]">
      Computer: {@text}
    </span>
    """
  end

  @doc "Saves the selection of the event `computer` in the socket."
  def select(socket, params) do
    names = Computer.names()
    assign(socket, computer: Computer.selection(params["computer"], names), computers: names)
  end
end
